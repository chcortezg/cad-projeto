#define _POSIX_C_SOURCE 200809L
#define _FILE_OFFSET_BITS 64
#include <errno.h>
#include <limits.h>
#include <mpi.h>
#include <omp.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

typedef struct {

    char assinatura[8];
    uint32_t versao;
    uint32_t flags;
    int64_t n;
    int64_t m;

} Cabecalho;

_Static_assert(sizeof(Cabecalho) == 32, "cabecalho CSR deve ter 32 bytes");

typedef struct {

    Cabecalho cabecalho;
    int64_t inicio;
    int64_t n;
    int64_t *offsets;
    int32_t *vizinhos;

} Grafo;

typedef struct {

    int32_t *dados;
    size_t tamanho;
    size_t capacidade;
    int falhou;

} Buffer;

static int meu_rank;

static void falhar(const char *mensagem)
{

    fprintf(stderr, "processo %d: %s\n", meu_rank, mensagem);
    MPI_Abort(MPI_COMM_WORLD, EXIT_FAILURE);
    exit(EXIT_FAILURE);

}

static void *alocar(size_t quantidade, size_t tamanho)
{

    if (tamanho && quantidade > SIZE_MAX / tamanho) {

        falhar("tamanho de alocacao excede SIZE_MAX");

    }

    void *p = calloc(quantidade ? quantidade : 1, tamanho);

    if (!p) {

        falhar("memoria insuficiente");

    }

    return p;

}

static int64_t inicio_particao(int rank, int processos, int64_t n)
{

    int64_t resto = n % processos;
    return rank * (n / processos) + (rank < resto ? rank : resto);

}

static int dono(int32_t vertice, int processos, int64_t n)
{

    int64_t base = n / processos;
    int64_t resto = n % processos;
    int64_t limite = (base + 1) * resto;

    if (vertice < limite) {

        return (int)(vertice / (base + 1));

    }

    return (int)(resto + (vertice - limite) / base);

}

static Grafo ler_grafo(const char *caminho, int rank, int processos)
{

    Grafo grafo = {0};
    FILE *arquivo = fopen(caminho, "rb");
    struct stat estado;

    if (!arquivo) {

        falhar("nao foi possivel abrir o grafo");

    }

    Cabecalho *h = &grafo.cabecalho;

    if (fread(h, sizeof *h, 1, arquivo) != 1 ||
        memcmp(h->assinatura, "BFSCSR1", 8) || h->versao != 1 ||
        h->flags > 1 || h->n <= 0 || h->n > INT32_MAX || h->m < 0 ||
        h->m > (INT64_MAX - 32 - (h->n + 1) * 8) / 4) {

        falhar("cabecalho CSR invalido ou nao suportado");

    }

    int64_t tamanho = 32 + (h->n + 1) * 8 + h->m * 4;

    if (fstat(fileno(arquivo), &estado) || estado.st_size != tamanho) {

        falhar("tamanho do arquivo CSR incorreto");

    }

    grafo.inicio = inicio_particao(rank, processos, h->n);
    grafo.n = inicio_particao(rank + 1, processos, h->n) - grafo.inicio;
    grafo.offsets = alocar((size_t)grafo.n + 1, sizeof *grafo.offsets);

    if (fseeko(arquivo, (off_t)(32 + grafo.inicio * 8), SEEK_SET) ||
        fread(grafo.offsets, sizeof *grafo.offsets, (size_t)grafo.n + 1, arquivo) != (size_t)grafo.n + 1) {

        falhar("erro ao ler offsets CSR");

    }

    for (int64_t i = 0; i <= grafo.n; i++) {

        if (grafo.offsets[i] < 0 || grafo.offsets[i] > h->m ||
            (i && grafo.offsets[i] < grafo.offsets[i - 1])) {

            falhar("offsets CSR invalidos");

        }

    }

    if ((rank == 0 && grafo.offsets[0] != 0) ||
        (rank == processos - 1 && grafo.offsets[grafo.n] != h->m)) {

        falhar("extremos dos offsets CSR invalidos");

    }

    int64_t primeiro_arco = grafo.offsets[0];
    int64_t arcos_locais = grafo.offsets[grafo.n] - primeiro_arco;
    grafo.vizinhos = alocar((size_t)arcos_locais, sizeof *grafo.vizinhos);

    if (fseeko(arquivo, (off_t)(32 + (h->n + 1) * 8 + primeiro_arco * 4), SEEK_SET) ||
        fread(grafo.vizinhos, sizeof *grafo.vizinhos, (size_t)arcos_locais, arquivo) != (size_t)arcos_locais) {

        falhar("erro ao ler vizinhos CSR");

    }

    fclose(arquivo);

    for (int64_t i = 0; i < arcos_locais; i++) {

        if (grafo.vizinhos[i] < 0 || grafo.vizinhos[i] >= h->n) {

            falhar("vertice fora dos limites no CSR");

        }

    }

    for (int64_t i = 0; i <= grafo.n; i++) {

        grafo.offsets[i] -= primeiro_arco;

    }

    return grafo;

}

static void liberar_grafo(Grafo *grafo)
{

    free(grafo->offsets);
    free(grafo->vizinhos);

}

static void acrescentar(Buffer *buffer, int32_t vertice)
{

    if (buffer->falhou) {

        return;

    }

    if (buffer->tamanho == buffer->capacidade) {

        size_t capacidade = buffer->capacidade ? buffer->capacidade * 2 : 256;

        if (capacidade > INT_MAX) {

            capacidade = INT_MAX;

        }

        if (buffer->tamanho == capacidade || capacidade > SIZE_MAX / sizeof *buffer->dados) {

            buffer->falhou = 1;
            return;

        }

        int32_t *dados = realloc(buffer->dados, capacidade * sizeof *dados);

        if (!dados) {

            buffer->falhou = 1;
            return;

        }

        buffer->dados = dados;
        buffer->capacidade = capacidade;

    }

    buffer->dados[buffer->tamanho++] = vertice;

}

static int calcular_deslocamentos(const int *contagens, int *deslocamentos, int processos)
{

    int64_t total = 0;

    for (int p = 0; p < processos; p++) {

        deslocamentos[p] = (int)total;
        total += contagens[p];

        if (contagens[p] < 0 || total > INT_MAX) {

            falhar("fronteira excede INT_MAX de MPI_Alltoallv; esta versao exige troca em lotes para esse caso");

        }

    }

    return (int)total;

}

static int bfs(const Grafo *grafo, int32_t origem, int processos, int threads,
               int32_t *distancias, double *tempo_bfs, double *tempo_coletivas)
{

    int32_t *fronteira = alocar((size_t)grafo->n, sizeof *fronteira);
    int32_t *proxima = alocar((size_t)grafo->n, sizeof *proxima);
    Buffer *buffers = alocar((size_t)threads, sizeof *buffers);
    int *envios = alocar((size_t)processos, sizeof *envios);
    int *recebimentos = alocar((size_t)processos, sizeof *recebimentos);
    int *desloc_envios = alocar((size_t)processos, sizeof *desloc_envios);
    int *desloc_recebimentos = alocar((size_t)processos, sizeof *desloc_recebimentos);
    int *cursores = alocar((size_t)processos, sizeof *cursores);
    int quantidade = 0;
    int64_t trabalho_global = 1;
    int nivel = 0;
    *tempo_coletivas = 0;

    MPI_Barrier(MPI_COMM_WORLD);
    double inicio_bfs = MPI_Wtime();

    if (origem >= grafo->inicio && origem < grafo->inicio + grafo->n) {

        distancias[origem - grafo->inicio] = 0;
        fronteira[quantidade++] = origem;

    }

    while (trabalho_global) {

        for (int t = 0; t < threads; t++) {

            buffers[t].tamanho = 0;

        }

        #pragma omp parallel num_threads(threads)
        {

            Buffer *buffer = &buffers[omp_get_thread_num()];

            #pragma omp for schedule(dynamic, 64)
            for (int i = 0; i < quantidade; i++) {

                int64_t local = fronteira[i] - grafo->inicio;

                for (int64_t e = grafo->offsets[local]; e < grafo->offsets[local + 1]; e++) {

                    int32_t v = grafo->vizinhos[e];

                    if (v >= grafo->inicio && v < grafo->inicio + grafo->n &&
                        distancias[v - grafo->inicio] != -1) {

                        continue;

                    }

                    acrescentar(buffer, v);

                }

            }

        }

        memset(envios, 0, (size_t)processos * sizeof *envios);

        for (int t = 0; t < threads; t++) {

            if (buffers[t].falhou) {

                falhar("buffer de descobertas sem memoria ou acima de INT_MAX");

            }

            for (size_t i = 0; i < buffers[t].tamanho; i++) {

                int p = dono(buffers[t].dados[i], processos, grafo->cabecalho.n);

                if (envios[p] == INT_MAX) {

                    falhar("contagem de envio excede INT_MAX");

                }

                envios[p]++;

            }

        }

        int total_envios = calcular_deslocamentos(envios, desloc_envios, processos);
        int32_t *enviar = alocar((size_t)total_envios, sizeof *enviar);
        memcpy(cursores, desloc_envios, (size_t)processos * sizeof *cursores);

        for (int t = 0; t < threads; t++) {

            for (size_t i = 0; i < buffers[t].tamanho; i++) {

                int32_t v = buffers[t].dados[i];
                int p = dono(v, processos, grafo->cabecalho.n);
                enviar[cursores[p]++] = v;

            }

        }

        double inicio = MPI_Wtime();
        MPI_Alltoall(envios, 1, MPI_INT, recebimentos, 1, MPI_INT, MPI_COMM_WORLD);
        *tempo_coletivas += MPI_Wtime() - inicio;

        int total_recebimentos = calcular_deslocamentos(recebimentos, desloc_recebimentos, processos);
        int32_t *receber = alocar((size_t)total_recebimentos, sizeof *receber);

        inicio = MPI_Wtime();
        MPI_Alltoallv(enviar, envios, desloc_envios, MPI_INT32_T,
                      receber, recebimentos, desloc_recebimentos, MPI_INT32_T, MPI_COMM_WORLD);
        *tempo_coletivas += MPI_Wtime() - inicio;

        quantidade = 0;

        for (int i = 0; i < total_recebimentos; i++) {

            int32_t v = receber[i];
            int64_t local = v - grafo->inicio;

            if (local < 0 || local >= grafo->n) {

                falhar("descoberta recebida pelo processo incorreto");

            }

            if (distancias[local] == -1) {

                distancias[local] = nivel + 1;
                proxima[quantidade++] = v;

            }

        }

        free(enviar);
        free(receber);
        int32_t *troca = fronteira;
        fronteira = proxima;
        proxima = troca;
        int64_t trabalho_local = quantidade;

        inicio = MPI_Wtime();
        MPI_Allreduce(&trabalho_local, &trabalho_global, 1, MPI_INT64_T, MPI_SUM, MPI_COMM_WORLD);
        *tempo_coletivas += MPI_Wtime() - inicio;
        nivel++;

    }

    *tempo_bfs = MPI_Wtime() - inicio_bfs;

    for (int t = 0; t < threads; t++) {

        free(buffers[t].dados);

    }

    free(buffers);
    free(fronteira);
    free(proxima);
    free(envios);
    free(recebimentos);
    free(desloc_envios);
    free(desloc_recebimentos);
    free(cursores);
    return nivel;

}

static void validar(const char *caminho, int32_t origem, const int32_t *resultado)
{

    Grafo grafo = ler_grafo(caminho, 0, 1);
    int32_t *referencia = alocar((size_t)grafo.n, sizeof *referencia);
    int32_t *fila = alocar((size_t)grafo.n, sizeof *fila);

    for (int64_t v = 0; v < grafo.n; v++) {

        referencia[v] = -1;

    }

    int64_t inicio = 0;
    int64_t fim = 1;
    fila[0] = origem;
    referencia[origem] = 0;

    while (inicio < fim) {

        int32_t u = fila[inicio++];

        for (int64_t e = grafo.offsets[u]; e < grafo.offsets[u + 1]; e++) {

            int32_t v = grafo.vizinhos[e];

            if (referencia[v] == -1) {

                referencia[v] = referencia[u] + 1;
                fila[fim++] = v;

            }

        }

    }

    for (int64_t v = 0; v < grafo.n; v++) {

        if (referencia[v] != resultado[v]) {

            fprintf(stderr, "vertice %lld: esperado %d, encontrado %d\n",
                    (long long)v, referencia[v], resultado[v]);
            falhar("validacao das distancias falhou");

        }

    }

    printf("validacao: OK (%lld distancias comparadas)\n", (long long)grafo.n);
    free(referencia);
    free(fila);
    liberar_grafo(&grafo);

}

static void escrever_distancias(const char *caminho, const int32_t *distancias, int64_t n)
{

    FILE *arquivo = fopen(caminho, "w");

    if (!arquivo) {

        falhar("nao foi possivel criar o arquivo de distancias");

    }

    fprintf(arquivo, "vertice,distancia\n");

    for (int64_t v = 0; v < n; v++) {

        fprintf(arquivo, "%lld,%d\n", (long long)v, distancias[v]);

    }

    int erro = ferror(arquivo);

    if (fclose(arquivo) || erro) {

        falhar("erro ao gravar distancias");

    }

}

static void escrever_csv(const char *caminho, const char *grafo, const Cabecalho *h,
                         int32_t origem, int64_t alcancados, int niveis,
                         int processos, int threads, const double tempos[3])
{

    FILE *arquivo = fopen(caminho, "a+");

    if (!arquivo || fseeko(arquivo, 0, SEEK_END)) {

        falhar("nao foi possivel abrir o CSV de metricas");

    }

    off_t tamanho = ftello(arquivo);

    if (tamanho < 0) {

        falhar("nao foi possivel consultar o tamanho do CSV");

    }

    if (tamanho == 0) {

        fprintf(arquivo, "versao,grafo,dirigido,n_vertices,m_arcos,fonte,alcancados,niveis,"
                         "processos,threads,tempo_carga_s,tempo_bfs_s,tempo_coletivas_s\n");

    } else {

        char linha[256];
        const char *esperado = "versao,grafo,dirigido,n_vertices,m_arcos,fonte,alcancados,niveis,"
                               "processos,threads,tempo_carga_s,tempo_bfs_s,tempo_coletivas_s\n";

        if (fseeko(arquivo, 0, SEEK_SET) || !fgets(linha, sizeof linha, arquivo) ||
            strcmp(linha, esperado) || fseeko(arquivo, 0, SEEK_END)) {

            falhar("CSV existente tem cabecalho incompativel");

        }

    }

    fprintf(arquivo, "mpi-openmp,\"");

    for (const char *s = grafo; *s; s++) {

        if (*s == '"') {

            fputc('"', arquivo);

        }

        fputc(*s, arquivo);

    }

    fprintf(arquivo, "\",%d,%lld,%lld,%d,%lld,%d,%d,%d,%.9f,%.9f,%.9f\n",
            !(h->flags & 1), (long long)h->n, (long long)h->m, origem,
            (long long)alcancados, niveis, processos, threads, tempos[0], tempos[1], tempos[2]);
    int erro = ferror(arquivo);

    if (fclose(arquivo) || erro) {

        falhar("erro ao gravar CSV de metricas");

    }

}

static int mesmo_arquivo(const char *a, const char *b)
{

    struct stat sa, sb;

    if (!a || !b) {

        return 0;

    }

    if (!strcmp(a, b) ||
        (!stat(a, &sa) && !stat(b, &sb) && sa.st_dev == sb.st_dev && sa.st_ino == sb.st_ino)) {

        return 1;

    }

    const char *barra_a = strrchr(a, '/');
    const char *barra_b = strrchr(b, '/');

    if (strcmp(barra_a ? barra_a + 1 : a, barra_b ? barra_b + 1 : b)) {

        return 0;

    }

    char *pasta_a = barra_a ? strndup(a, barra_a == a ? 1 : (size_t)(barra_a - a)) : strdup(".");
    char *pasta_b = barra_b ? strndup(b, barra_b == b ? 1 : (size_t)(barra_b - b)) : strdup(".");

    if (!pasta_a || !pasta_b) {

        falhar("memoria insuficiente ao conferir caminhos");

    }

    int iguais = !stat(pasta_a, &sa) && !stat(pasta_b, &sb) &&
                 sa.st_dev == sb.st_dev && sa.st_ino == sb.st_ino;
    free(pasta_a);
    free(pasta_b);
    return iguais;

}

int main(int argc, char **argv)
{

    int suporte;
    MPI_Init_thread(&argc, &argv, MPI_THREAD_FUNNELED, &suporte);
    MPI_Comm_rank(MPI_COMM_WORLD, &meu_rank);
    int processos;
    MPI_Comm_size(MPI_COMM_WORLD, &processos);

    if (suporte < MPI_THREAD_FUNNELED) {

        falhar("MPI nao oferece MPI_THREAD_FUNNELED");

    }

    int32_t origem = 0;
    int conferir = 0;
    int origem_definida = 0;
    int argumentos_validos = argc >= 2;
    const char *arquivo_distancias = NULL;
    const char *arquivo_csv = NULL;

    for (int i = 2; i < argc; i++) {

        if (!strcmp(argv[i], "--validar") && !conferir) {

            conferir = 1;

        } else if (!strcmp(argv[i], "--distancias") && !arquivo_distancias && i + 1 < argc) {

            arquivo_distancias = argv[++i];

        } else if (!strcmp(argv[i], "--csv") && !arquivo_csv && i + 1 < argc) {

            arquivo_csv = argv[++i];

        } else if (!origem_definida && argv[i][0] >= '0' && argv[i][0] <= '9') {

            char *fim;
            errno = 0;
            long valor = strtol(argv[i], &fim, 10);

            if (errno || *fim || valor > INT32_MAX) {

                argumentos_validos = 0;

            } else {

                origem = (int32_t)valor;
                origem_definida = 1;

            }

        } else {

            argumentos_validos = 0;

        }

    }

    if (!argumentos_validos) {

        if (meu_rank == 0) {

            fprintf(stderr, "uso: %s <grafo.csr.bin> [origem] [--validar] "
                            "[--distancias arquivo.csv] [--csv metricas.csv]\n", argv[0]);

        }

        MPI_Finalize();
        return EXIT_FAILURE;

    }

    if (mesmo_arquivo(argv[1], arquivo_distancias) || mesmo_arquivo(argv[1], arquivo_csv) ||
        mesmo_arquivo(arquivo_distancias, arquivo_csv)) {

        falhar("grafo, distancias e metricas devem usar arquivos diferentes");

    }

    omp_set_dynamic(0);
    int threads = 1;

    #pragma omp parallel
    {

        #pragma omp single
        threads = omp_get_num_threads();

    }

    int minimo_threads, maximo_threads;
    MPI_Allreduce(&threads, &minimo_threads, 1, MPI_INT, MPI_MIN, MPI_COMM_WORLD);
    MPI_Allreduce(&threads, &maximo_threads, 1, MPI_INT, MPI_MAX, MPI_COMM_WORLD);

    if (minimo_threads != maximo_threads) {

        falhar("configure o mesmo numero de threads em todos os processos");

    }

    MPI_Barrier(MPI_COMM_WORLD);
    double inicio = MPI_Wtime();
    Grafo grafo = ler_grafo(argv[1], meu_rank, processos);
    double tempos[3] = {MPI_Wtime() - inicio, 0, 0};
    Cabecalho h = grafo.cabecalho;
    Cabecalho cabecalho_raiz = h;
    MPI_Bcast(&cabecalho_raiz, sizeof cabecalho_raiz, MPI_BYTE, 0, MPI_COMM_WORLD);

    if (memcmp(&h, &cabecalho_raiz, sizeof h)) {

        falhar("processos leram cabecalhos diferentes");

    }

    if (origem >= h.n) {

        falhar("origem fora dos limites do grafo");

    }

    int32_t *distancias = alocar((size_t)grafo.n, sizeof *distancias);

    for (int64_t i = 0; i < grafo.n; i++) {

        distancias[i] = -1;

    }

    int niveis = bfs(&grafo, origem, processos, threads, distancias, &tempos[1], &tempos[2]);
    double maximos[3];
    MPI_Reduce(tempos, maximos, 3, MPI_DOUBLE, MPI_MAX, 0, MPI_COMM_WORLD);
    int64_t alcancados_locais = 0;

    for (int64_t i = 0; i < grafo.n; i++) {

        alcancados_locais += distancias[i] >= 0;

    }

    int64_t alcancados;
    MPI_Reduce(&alcancados_locais, &alcancados, 1, MPI_INT64_T, MPI_SUM, 0, MPI_COMM_WORLD);

    if (conferir || arquivo_distancias) {

        int32_t *todas = meu_rank == 0 ? alocar((size_t)h.n, sizeof *todas) : NULL;
        int *contagens = alocar((size_t)processos, sizeof *contagens);
        int *deslocamentos = alocar((size_t)processos, sizeof *deslocamentos);

        for (int p = 0; p < processos; p++) {

            deslocamentos[p] = (int)inicio_particao(p, processos, h.n);
            contagens[p] = (int)(inicio_particao(p + 1, processos, h.n) - deslocamentos[p]);

        }

        MPI_Gatherv(distancias, (int)grafo.n, MPI_INT32_T, todas,
                    contagens, deslocamentos, MPI_INT32_T, 0, MPI_COMM_WORLD);

        if (meu_rank == 0) {

            if (conferir) {

                validar(argv[1], origem, todas);

            }

            if (arquivo_distancias) {

                escrever_distancias(arquivo_distancias, todas, h.n);

            }

        }

        free(todas);
        free(contagens);
        free(deslocamentos);

    }

    if (meu_rank == 0) {

        printf("MPI + OpenMP | processos = %d | threads/processo = %d | origem = %d\n",
               processos, threads, origem);
        printf("alcancados = %lld de %lld | niveis = %d | carga = %.6f s | "
               "BFS = %.9f s | coletivas = %.9f s\n",
               (long long)alcancados, (long long)h.n, niveis, maximos[0], maximos[1], maximos[2]);

        if (arquivo_csv) {

            escrever_csv(arquivo_csv, argv[1], &h, origem, alcancados, niveis,
                          processos, threads, maximos);

        }

    }

    free(distancias);
    liberar_grafo(&grafo);
    MPI_Finalize();
    return EXIT_SUCCESS;

}
