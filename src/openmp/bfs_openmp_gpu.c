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
        (h->m > 0 && fread(grafo.vizinhos, sizeof *grafo.vizinhos, (size_t)h->m, arquivo) !=
            (size_t)h->m)) {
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

static void verificar_saida_distinta(const char *referencia, const char *saida,
                                     const char *mensagem_igual)
{
    if (!referencia || !saida) {
        return;
    }
    if (strcmp(referencia, saida) == 0) {
        falhar(mensagem_igual);
    }

    struct stat estado_ref;
    struct stat estado_saida;
    if (stat(referencia, &estado_ref) != 0) {
        if (errno == ENOENT) {
            return;
        }
        perror(referencia);
        exit(EXIT_FAILURE);
    }
    if (stat(saida, &estado_saida) == 0) {
        if (estado_ref.st_dev == estado_saida.st_dev &&
            estado_ref.st_ino == estado_saida.st_ino) {
            falhar(mensagem_igual);
        }
    } else if (errno != ENOENT) {
        perror(saida);
        exit(EXIT_FAILURE);
    }
}

static int32_t ler_inteiro_faixa(const char *texto, long minimo, long maximo,
                                 const char *rotulo)
{
    errno = 0;
    char *fim = NULL;
    long valor = strtol(texto, &fim, 10);
    if (errno || fim == texto || *fim != '\0' || valor < minimo || valor > maximo) {
        fprintf(stderr, "erro: %s invalido: %s\n", rotulo, texto);
        exit(EXIT_FAILURE);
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

static void escrever_csv(const char *caminho, const char *grafo_path,
                         const CabecalhoCSR *h, const char *dispositivo,
                         int32_t origem, int repeticao, int32_t alcancados,
                         int niveis, double tempo_carga, double tempo_h2d,
                         double tempo_bfs, double tempo_d2h)
{
    FILE *arquivo = fopen(caminho, "a+");
    if (!arquivo || fseeko(arquivo, 0, SEEK_END) != 0) {
        if (arquivo) fclose(arquivo);
        falhar("nao foi possivel abrir o CSV de metricas");
    }

    off_t tamanho = ftello(arquivo);
    if (tamanho < 0) {
        fclose(arquivo);
        falhar("nao foi possivel consultar o tamanho do CSV");
    }

    const char *cabecalho =
        "versao,grafo,dirigido,n_vertices,m_arcos,dispositivo,fonte,repeticao,"
        "alcancados,niveis,tempo_carga_s,tempo_copia_h2d_s,tempo_bfs_s,tempo_copia_d2h_s\n";

    if (tamanho == 0) {
        fprintf(arquivo, "%s", cabecalho);
    } else {
        char linha[256];
        if (fseeko(arquivo, 0, SEEK_SET) != 0 || !fgets(linha, sizeof linha, arquivo) ||
            strcmp(linha, cabecalho) != 0 || fseeko(arquivo, 0, SEEK_END) != 0) {
            fclose(arquivo);
            falhar("CSV existente tem cabecalho incompativel");
        }
    }

    int dirigido = !(h->flags & 1);
    fprintf(arquivo, "openmp-gpu,\"");
    for (const char *s = grafo_path; *s; s++) {
        if (*s == '"') fputc('"', arquivo);
        fputc(*s, arquivo);
    }
    fprintf(arquivo, "\",%d,%lld,%lld,%s,%d,%d,%d,%d,%.6f,%.6f,%.9f,%.6f\n",
            dirigido, (long long)h->n, (long long)h->m, dispositivo,
            origem, repeticao, alcancados, niveis,
            tempo_carga, tempo_h2d, tempo_bfs, tempo_d2h);

    int erro = ferror(arquivo);
    if (fclose(arquivo) != 0 || erro) {
        falhar("erro ao gravar CSV de metricas");
    }
}

static double executar_bfs_gpu(int32_t n, int64_t quantidade_vizinhos,
                               int32_t origem, const int64_t *offsets,
                               const int32_t *vizinhos, int32_t *distancias,
                               int32_t *fronteira_a, int32_t *fronteira_b,
                               int32_t *candidatos, int *niveis_out)
{
    #pragma omp target teams distribute parallel for \
        map(alloc: distancias[0:n], fronteira_a[0:n], \
                   fronteira_b[0:n], candidatos[0:n]) \
        firstprivate(n, origem)
    for (int32_t v = 0; v < n; v++) {
        distancias[v] = (v == origem) ? 0 : -1;
        fronteira_a[v] = (v == origem) ? 1 : 0;
        fronteira_b[v] = 0;
        candidatos[v] = 0;
    }

    int fronteira_a_ativa = 1;
    int nivel = 0;
    int32_t descobertos = 1;

    double inicio_bfs = omp_get_wtime();
    while (descobertos > 0) {
        #pragma omp target teams distribute parallel for \
            map(alloc: offsets[0:n + 1], vizinhos[0:quantidade_vizinhos], \
                       fronteira_a[0:n], fronteira_b[0:n], candidatos[0:n]) \
            firstprivate(n, fronteira_a_ativa)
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
            map(alloc: distancias[0:n], fronteira_a[0:n], \
                       fronteira_b[0:n], candidatos[0:n]) \
            map(tofrom: descobertos) \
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
    double tempo_bfs = omp_get_wtime() - inicio_bfs;

    *niveis_out = nivel + 1;
    return tempo_bfs;
}

int main(int argc, char **argv)
{
    if (argc < 2) {
        fprintf(stderr, "uso: %s <grafo.csr.bin> [origem] [--reps N] [--validar] "
                        "[--distancias arquivo.csv] [--csv metricas.csv] [--exigir-gpu]\n",
                argv[0]);
        return EXIT_FAILURE;
    }

    int32_t origem = 0;
    int origem_informada = 0;
    int repeticoes = 1;
    int reps_informadas = 0;
    int validar = 0;
    int exigir_gpu = 0;
    const char *arquivo_distancias = NULL;
    const char *arquivo_csv = NULL;

    for (int i = 2; i < argc; i++) {
        if (strcmp(argv[i], "--validar") == 0 && !validar) {
            validar = 1;
        } else if (strcmp(argv[i], "--exigir-gpu") == 0 && !exigir_gpu) {
            exigir_gpu = 1;
        } else if (strcmp(argv[i], "--reps") == 0 && !reps_informadas && i + 1 < argc) {
            repeticoes = ler_inteiro_faixa(argv[++i], 1, INT_MAX, "reps");
            reps_informadas = 1;
        } else if (strcmp(argv[i], "--distancias") == 0 &&
                   !arquivo_distancias && i + 1 < argc) {
            arquivo_distancias = argv[++i];
        } else if (strcmp(argv[i], "--csv") == 0 &&
                   !arquivo_csv && i + 1 < argc) {
            arquivo_csv = argv[++i];
        } else if (argv[i][0] != '-' && !origem_informada) {
            origem = ler_inteiro_faixa(argv[i], 0, INT32_MAX, "origem");
            origem_informada = 1;
        } else {
            fprintf(stderr, "erro: argumento invalido: %s\n", argv[i]);
            return EXIT_FAILURE;
        }
    }

    double inicio_carga = omp_get_wtime();
    Grafo grafo = ler_grafo(argv[1]);
    double tempo_carga = omp_get_wtime() - inicio_carga;

    int32_t n = (int32_t)grafo.cabecalho.n;
    int64_t m = grafo.cabecalho.m;
    if (origem >= n) {
        falhar("origem fora dos limites do grafo");
    }
    verificar_saida_distinta(argv[1], arquivo_distancias,
                             "arquivo de distancias nao pode sobrescrever o grafo");
    verificar_saida_distinta(argv[1], arquivo_csv,
                             "arquivo CSV nao pode sobrescrever o grafo");
    verificar_saida_distinta(arquivo_distancias, arquivo_csv,
                             "arquivos de distancias e metricas devem ser distintos");

    int32_t *distancias = alocar((size_t)n, sizeof *distancias);
    int32_t *fronteira_a = alocar((size_t)n, sizeof *fronteira_a);
    int32_t *fronteira_b = alocar((size_t)n, sizeof *fronteira_b);
    int32_t *candidatos = alocar((size_t)n, sizeof *candidatos);
    double *tempos_bfs = alocar((size_t)repeticoes, sizeof *tempos_bfs);
    int64_t *offsets = grafo.offsets;
    int32_t *vizinhos = grafo.vizinhos;

    int dispositivo_inicial = 1;
    #pragma omp target map(from: dispositivo_inicial)
    {
        dispositivo_inicial = omp_is_initial_device();
    }

    if (exigir_gpu && dispositivo_inicial) {
        free(grafo.offsets);
        free(grafo.vizinhos);
        free(distancias);
        free(fronteira_a);
        free(fronteira_b);
        free(candidatos);
        free(tempos_bfs);
        falhar("OpenMP executando em host (fallback) com --exigir-gpu ativo");
    }

    int64_t quantidade_vizinhos = m ? m : 1;

    double inicio_h2d = omp_get_wtime();
    #pragma omp target enter data \
        map(to: offsets[0:n + 1], vizinhos[0:quantidade_vizinhos]) \
        map(alloc: distancias[0:n], fronteira_a[0:n], fronteira_b[0:n], candidatos[0:n])
    double tempo_copia_h2d = omp_get_wtime() - inicio_h2d;

    int niveis = 0;
    /* Aquecimento (fora das medicoes) */
    (void)executar_bfs_gpu(n, quantidade_vizinhos, origem, offsets, vizinhos,
                           distancias, fronteira_a, fronteira_b, candidatos, &niveis);

    double soma_bfs = 0.0;
    for (int rep = 0; rep < repeticoes; rep++) {
        tempos_bfs[rep] = executar_bfs_gpu(n, quantidade_vizinhos, origem, offsets, vizinhos,
                                           distancias, fronteira_a, fronteira_b,
                                           candidatos, &niveis);
        soma_bfs += tempos_bfs[rep];
    }

    double inicio_d2h = omp_get_wtime();
    #pragma omp target update from(distancias[0:n])
    double tempo_copia_d2h = omp_get_wtime() - inicio_d2h;

    #pragma omp target exit data \
        map(delete: offsets[0:n + 1], vizinhos[0:quantidade_vizinhos], \
                    distancias[0:n], fronteira_a[0:n], fronteira_b[0:n], candidatos[0:n])

    int32_t alcancados = 0;
    for (int32_t v = 0; v < n; v++) {
        if (distancias[v] >= 0) {
            alcancados++;
        }
    }

    double media_bfs = soma_bfs / repeticoes;
    double total_gpu = tempo_copia_h2d + media_bfs + tempo_copia_d2h;
    const char *disp_str = dispositivo_inicial ? "host (fallback)" : "GPU";
    const char *disp_csv = dispositivo_inicial ? "host-fallback" : "GPU";

    printf("OpenMP offloading | dispositivo: %s | vertices: %d | arcos: %" PRId64 "\n",
           disp_str, n, m);
    printf("origem: %d | alcancados: %d de %d | niveis: %d\n",
           origem, alcancados, n, niveis);
    printf("carga: %.6f s | copia H2D: %.6f s | BFS: %.6f s (media de %d execucoes) | "
           "copia D2H: %.6f s | total GPU: %.6f s\n",
           tempo_carga, tempo_copia_h2d, media_bfs, repeticoes,
           tempo_copia_d2h, total_gpu);

    if (validar) {
        if (!validar_sequencial(&grafo, origem, distancias)) {
            fprintf(stderr, "validacao: FALHOU\n");
            free(grafo.offsets);
            free(grafo.vizinhos);
            free(distancias);
            free(fronteira_a);
            free(fronteira_b);
            free(candidatos);
            free(tempos_bfs);
            return EXIT_FAILURE;
        }
        printf("validacao: OK\n");
    }
    if (arquivo_distancias) {
        escrever_distancias(arquivo_distancias, distancias, n);
    }
    if (arquivo_csv) {
        for (int rep = 0; rep < repeticoes; rep++) {
            escrever_csv(arquivo_csv, argv[1], &grafo.cabecalho, disp_csv,
                         origem, rep + 1, alcancados, niveis,
                         tempo_carga, tempo_copia_h2d, tempos_bfs[rep], tempo_copia_d2h);
        }
    }

    free(grafo.offsets);
    free(grafo.vizinhos);
    free(distancias);
    free(fronteira_a);
    free(fronteira_b);
    free(candidatos);
    free(tempos_bfs);
    return EXIT_SUCCESS;
}
