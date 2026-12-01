#define _FILE_OFFSET_BITS 64
#define _POSIX_C_SOURCE 200809L
#include <errno.h>
#include <inttypes.h>
#include <limits.h>
#include <omp.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#if defined(_WIN32) && !defined(__MINGW32__)
#define fseeko _fseeki64
#define ftello _ftelli64
#endif

typedef struct {
    char assinatura[8];
    uint32_t versao;
    uint32_t flags;
    int64_t n;
    int64_t m;
} CabecalhoCSR;

_Static_assert(sizeof(CabecalhoCSR) == 32, "cabecalho CSR deve ter 32 bytes");

typedef struct {
    CabecalhoCSR cabecalho;
    int64_t *offsets;
    int32_t *vizinhos;
} Grafo;

static void falhar(const char *mensagem)
{
    fprintf(stderr, "erro: %s\n", mensagem);
    exit(EXIT_FAILURE);
}

static void *alocar(size_t quantidade, size_t tamanho)
{
    if (quantidade != 0 && tamanho > SIZE_MAX / quantidade) {
        falhar("tamanho de alocacao excede o limite");
    }

    void *memoria = calloc(quantidade ? quantidade : 1, tamanho ? tamanho : 1);
    if (!memoria) {
        falhar("sem memoria");
    }
    return memoria;
}

static Grafo ler_grafo(const char *caminho)
{
    Grafo grafo = {0};
    FILE *arquivo = fopen(caminho, "rb");
    if (!arquivo) {
        perror(caminho);
        exit(EXIT_FAILURE);
    }

    CabecalhoCSR *h = &grafo.cabecalho;
    if (fread(h, sizeof *h, 1, arquivo) != 1 ||
        memcmp(h->assinatura, "BFSCSR1", 8) != 0 ||
        h->versao != 1 || h->flags > 1 || h->n <= 0 ||
        h->n > INT32_MAX || h->m < 0 ||
        h->m > (INT64_MAX - 32 - (h->n + 1) * 8) / 4 ||
        (uint64_t)h->m > SIZE_MAX / sizeof *grafo.vizinhos) {
        fclose(arquivo);
        falhar("cabecalho CSR invalido ou nao suportado");
    }

    int64_t tamanho_esperado = 32 + (h->n + 1) * 8 + h->m * 4;
    if (fseeko(arquivo, 0, SEEK_END) != 0 ||
        (int64_t)ftello(arquivo) != tamanho_esperado ||
        fseeko(arquivo, 32, SEEK_SET) != 0) {
        fclose(arquivo);
        falhar("tamanho do arquivo CSR incorreto ou impossivel de consultar");
    }

    grafo.offsets = alocar((size_t)h->n + 1, sizeof *grafo.offsets);
    size_t quantidade_vizinhos = h->m ? (size_t)h->m : 1;
    grafo.vizinhos = alocar(quantidade_vizinhos, sizeof *grafo.vizinhos);

    if (fread(grafo.offsets, sizeof *grafo.offsets, (size_t)h->n + 1, arquivo) !=
            (size_t)h->n + 1 ||
        fread(grafo.vizinhos, sizeof *grafo.vizinhos, (size_t)h->m, arquivo) !=
            (size_t)h->m) {
        fclose(arquivo);
        falhar("erro ao ler arrays CSR");
    }
    fclose(arquivo);

    if (h->m == 0) {
        grafo.vizinhos[0] = 0;
    }

    if (grafo.offsets[0] != 0 || grafo.offsets[h->n] != h->m) {
        falhar("extremos dos offsets CSR invalidos");
    }
    for (int64_t i = 0; i < h->n; i++) {
        if (grafo.offsets[i] < 0 || grafo.offsets[i] > grafo.offsets[i + 1] ||
            grafo.offsets[i + 1] > h->m) {
            falhar("offsets CSR invalidos");
        }
    }
    for (int64_t i = 0; i < h->m; i++) {
        if (grafo.vizinhos[i] < 0 || grafo.vizinhos[i] >= h->n) {
            falhar("vertice fora dos limites no CSR");
        }
    }

    return grafo;
}

static void verificar_saida_distinta(const char *entrada, const char *saida)
{
    struct stat estado_entrada;
    struct stat estado_saida;
    if (stat(entrada, &estado_entrada) != 0) {
        perror(entrada);
        exit(EXIT_FAILURE);
    }
    if (stat(saida, &estado_saida) == 0) {
        if (estado_entrada.st_dev == estado_saida.st_dev &&
            estado_entrada.st_ino == estado_saida.st_ino) {
            falhar("arquivo de distancias nao pode sobrescrever o grafo");
        }
    } else if (errno != ENOENT) {
        perror(saida);
        exit(EXIT_FAILURE);
    }
}

static int32_t ler_origem(const char *texto)
{
    errno = 0;
    char *fim = NULL;
    long valor = strtol(texto, &fim, 10);
    if (errno || fim == texto || *fim != '\0' || valor < 0 || valor > INT32_MAX) {
        falhar("origem deve ser um inteiro entre 0 e INT32_MAX");
    }
    return (int32_t)valor;
}

static int validar_sequencial(const Grafo *grafo, int32_t origem,
                              const int32_t *distancias)
{
    int32_t n = (int32_t)grafo->cabecalho.n;
    int32_t *referencia = alocar((size_t)n, sizeof *referencia);
    int32_t *fila = alocar((size_t)n, sizeof *fila);
    for (int32_t v = 0; v < n; v++) {
        referencia[v] = -1;
    }

    int32_t inicio = 0;
    int32_t fim = 0;
    referencia[origem] = 0;
    fila[fim++] = origem;
    while (inicio < fim) {
        int32_t v = fila[inicio++];
        for (int64_t e = grafo->offsets[v]; e < grafo->offsets[v + 1]; e++) {
            int32_t u = grafo->vizinhos[e];
            if (referencia[u] == -1) {
                referencia[u] = referencia[v] + 1;
                fila[fim++] = u;
            }
        }
    }

    int iguais = 1;
    for (int32_t v = 0; v < n; v++) {
        if (referencia[v] != distancias[v]) {
            iguais = 0;
            break;
        }
    }
    free(referencia);
    free(fila);
    return iguais;
}

static void escrever_distancias(const char *caminho, const int32_t *distancias,
                                int32_t n)
{
    FILE *arquivo = fopen(caminho, "w");
    if (!arquivo) {
        perror(caminho);
        exit(EXIT_FAILURE);
    }
    if (fprintf(arquivo, "vertice,distancia\n") < 0) {
        fclose(arquivo);
        falhar("erro ao escrever cabecalho das distancias");
    }
    for (int32_t v = 0; v < n; v++) {
        if (fprintf(arquivo, "%d,%d\n", v, distancias[v]) < 0) {
            fclose(arquivo);
            falhar("erro ao escrever distancias");
        }
    }
    if (fclose(arquivo) != 0) {
        falhar("erro ao fechar arquivo de distancias");
    }
}

int main(int argc, char **argv)
{
    if (argc < 2) {
        fprintf(stderr, "uso: %s <grafo.csr.bin> [origem] [--validar] "
                        "[--distancias arquivo.csv]\n", argv[0]);
        return EXIT_FAILURE;
    }

    int32_t origem = 0;
    int origem_informada = 0;
    int validar = 0;
    const char *arquivo_distancias = NULL;
    for (int i = 2; i < argc; i++) {
        if (strcmp(argv[i], "--validar") == 0 && !validar) {
            validar = 1;
        } else if (strcmp(argv[i], "--distancias") == 0 &&
                   !arquivo_distancias && i + 1 < argc) {
            arquivo_distancias = argv[++i];
        } else if (argv[i][0] != '-' && !origem_informada) {
            origem = ler_origem(argv[i]);
            origem_informada = 1;
        } else {
            fprintf(stderr, "erro: argumento invalido: %s\n", argv[i]);
            return EXIT_FAILURE;
        }
    }

    Grafo grafo = ler_grafo(argv[1]);
    int32_t n = (int32_t)grafo.cabecalho.n;
    int64_t m = grafo.cabecalho.m;
    if (origem >= n) {
        falhar("origem fora dos limites do grafo");
    }
    if (arquivo_distancias) {
        verificar_saida_distinta(argv[1], arquivo_distancias);
    }

    int32_t *distancias = alocar((size_t)n, sizeof *distancias);
    int32_t *fronteira_a = alocar((size_t)n, sizeof *fronteira_a);
    int32_t *fronteira_b = alocar((size_t)n, sizeof *fronteira_b);
    int32_t *candidatos = alocar((size_t)n, sizeof *candidatos);
    int64_t *offsets = grafo.offsets;
    int32_t *vizinhos = grafo.vizinhos;
    for (int32_t v = 0; v < n; v++) {
        distancias[v] = -1;
    }
    distancias[origem] = 0;
    fronteira_a[origem] = 1;

    int dispositivo_inicial = 1;
    #pragma omp target map(from: dispositivo_inicial)
    {
        dispositivo_inicial = omp_is_initial_device();
    }

    int fronteira_a_ativa = 1;
    int nivel = 0;
    int32_t descobertos = 1;
    double tempo_bfs;
    double inicio_total = omp_get_wtime();
    double inicio_bfs;

    int64_t quantidade_vizinhos = m ? m : 1;
    #pragma omp target data map(to: offsets[0:n + 1], \
                                vizinhos[0:quantidade_vizinhos], \
                                fronteira_a[0:n], fronteira_b[0:n], \
                                candidatos[0:n]) \
                           map(tofrom: distancias[0:n])
    {
        inicio_bfs = omp_get_wtime();
        while (descobertos > 0) {
            #pragma omp target teams distribute parallel for \
                firstprivate(n, nivel, fronteira_a_ativa)
            for (int32_t v = 0; v < n; v++) {
                int ativo = fronteira_a_ativa ? fronteira_a[v] : fronteira_b[v];
                if (ativo) {
                    for (int64_t e = offsets[v]; e < offsets[v + 1]; e++) {
                        int32_t u = vizinhos[e];
                        #pragma omp atomic write
                        candidatos[u] = 1;
                    }
                }
            }

            descobertos = 0;
            #pragma omp target teams distribute parallel for \
                firstprivate(n, nivel, fronteira_a_ativa) \
                reduction(+:descobertos)
            for (int32_t v = 0; v < n; v++) {
                if (distancias[v] == -1 && candidatos[v]) {
                    distancias[v] = nivel + 1;
                    if (fronteira_a_ativa) {
                        fronteira_b[v] = 1;
                    } else {
                        fronteira_a[v] = 1;
                    }
                    descobertos++;
                } else if (fronteira_a_ativa) {
                    fronteira_b[v] = 0;
                } else {
                    fronteira_a[v] = 0;
                }
                candidatos[v] = 0;
            }

            if (descobertos > 0) {
                nivel++;
                fronteira_a_ativa = !fronteira_a_ativa;
            }
        }
        tempo_bfs = omp_get_wtime() - inicio_bfs;
    }
    double tempo_total = omp_get_wtime() - inicio_total;

    int32_t alcancados = 0;
    for (int32_t v = 0; v < n; v++) {
        if (distancias[v] >= 0) {
            alcancados++;
        }
    }

    printf("OpenMP offloading | dispositivo: %s | vertices: %d | arcos: %" PRId64 "\n",
           dispositivo_inicial ? "host (fallback)" : "GPU", n, m);
    printf("origem: %d | alcancados: %d de %d | niveis: %d\n",
           origem, alcancados, n, nivel + 1);
    printf("BFS: %.6f s | total com transferencias: %.6f s\n",
           tempo_bfs, tempo_total);

    if (validar) {
        if (!validar_sequencial(&grafo, origem, distancias)) {
            fprintf(stderr, "validacao: FALHOU\n");
            free(grafo.offsets);
            free(grafo.vizinhos);
            free(distancias);
            free(fronteira_a);
            free(fronteira_b);
            free(candidatos);
            return EXIT_FAILURE;
        }
        printf("validacao: OK\n");
    }
    if (arquivo_distancias) {
        escrever_distancias(arquivo_distancias, distancias, n);
    }

    free(grafo.offsets);
    free(grafo.vizinhos);
    free(distancias);
    free(fronteira_a);
    free(fronteira_b);
    free(candidatos);
    return EXIT_SUCCESS;
}
