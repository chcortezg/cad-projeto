#define _POSIX_C_SOURCE 200809L
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <time.h>

#define ARQUIVO_SAIDA "sequencial.csv"
#define VERTICE_ORIGEM 0
#define NAO_VISITADO -1

typedef struct {
    char     assinatura[8]; // "BFSCSR1"
    uint32_t versao; // 1
    uint32_t flags; // bit 0 ligado = grafo nao dirigido
    int64_t  num_vertices;
    int64_t  num_arcos;
} Cabecalho;

static double agora(void)
{
    struct timespec instante;
    clock_gettime(CLOCK_MONOTONIC, &instante);
    return instante.tv_sec + instante.tv_nsec * 1e-9;
}

// Le o cabecalho e confere se o arquivo e um binario do preprocessador com o tamanho esperado. Retorna 1 se estiver tudo certo.
static int checarArquivo(FILE *arquivo, Cabecalho *cabecalho)
{
    if (fread(cabecalho, sizeof *cabecalho, 1, arquivo) != 1) return 0;
    if (memcmp(cabecalho->assinatura, "BFSCSR1", 8) != 0) return 0;
    if (cabecalho->versao != 1) return 0;
    if (cabecalho->flags > 1) return 0;
    if (cabecalho->num_vertices <= 0 || cabecalho->num_vertices > INT32_MAX) return 0;
    if (cabecalho->num_arcos < 0) return 0;

    long long tamanho_esperado = (long long)sizeof *cabecalho
                               + (cabecalho->num_vertices + 1) * (long long)sizeof(int64_t)
                               + cabecalho->num_arcos * (long long)sizeof(int32_t);

    fseek(arquivo, 0, SEEK_END);
    long long tamanho_real = ftell(arquivo);
    fseek(arquivo, sizeof *cabecalho, SEEK_SET);

    return tamanho_real == tamanho_esperado;
}

static int processarGrafoSequencialOrigem(const int64_t *inicio_vizinhos, const int32_t *vizinhos,
                                          int32_t origem, int32_t *nivel_do_vertice,
                                          int32_t *fila, int32_t *alcancados)
{
    int32_t proximo_da_fila = 0;
    int32_t fim_da_fila = 0;

    nivel_do_vertice[origem] = 0;
    fila[fim_da_fila++] = origem;

    while (proximo_da_fila < fim_da_fila) {
        int32_t vertice_atual = fila[proximo_da_fila++];

        for (int64_t posicao = inicio_vizinhos[vertice_atual];
             posicao < inicio_vizinhos[vertice_atual + 1]; posicao++) {
            int32_t vizinho = vizinhos[posicao];

            if (nivel_do_vertice[vizinho] == NAO_VISITADO) {
                nivel_do_vertice[vizinho] = nivel_do_vertice[vertice_atual] + 1;
                fila[fim_da_fila++] = vizinho;
            }
        }
    }

    *alcancados = fim_da_fila;

    int32_t ultimo_vertice = fila[fim_da_fila - 1];
    return nivel_do_vertice[ultimo_vertice] + 1;
}

static inline int processarGrafoSequencial(const int64_t *inicio_vizinhos, const int32_t *vizinhos,
                                           int32_t *nivel_do_vertice, int32_t *fila,
                                           int32_t *alcancados)
{
    return processarGrafoSequencialOrigem(inicio_vizinhos, vizinhos, VERTICE_ORIGEM,
                                          nivel_do_vertice, fila, alcancados);
}

static int lerInteiro(const char *texto, long minimo, long maximo, long *saida)
{
    errno = 0;
    char *fim = NULL;
    long valor = strtol(texto, &fim, 10);
    if (errno || fim == texto || *fim != '\0' || valor < minimo || valor > maximo) {
        return 0;
    }
    *saida = valor;
    return 1;
}

// Acrescenta uma linha no CSV (escreve o cabecalho se o arquivo estiver vazio).
static void gerarOutput(const char *caminho_csv, const char *nome_grafo, const Cabecalho *cabecalho,
                        int32_t origem, int repeticao, int32_t alcancados, int niveis,
                        double tempo_carga, double tempo_bfs)
{
    FILE *saida = fopen(caminho_csv, "a");

    if (saida == NULL) {
        perror(caminho_csv);
        return;
    }

    fseek(saida, 0, SEEK_END);
    if (ftell(saida) == 0) {
        fprintf(saida, "versao,grafo,dirigido,n_vertices,m_arcos,fonte,repeticao,"
                       "alcancados,niveis,tempo_carga_s,tempo_bfs_s\n");
    }

    int dirigido = !(cabecalho->flags & 1);

    fprintf(saida, "sequencial,\"");
    for (const char *s = nome_grafo; *s; s++) {
        if (*s == '"') fputc('"', saida);
        fputc(*s, saida);
    }
    fprintf(saida, "\",%d,%lld,%lld,%d,%d,%d,%d,%.6f,%.9f\n",
            dirigido, (long long)cabecalho->num_vertices,
            (long long)cabecalho->num_arcos, origem, repeticao, alcancados, niveis,
            tempo_carga, tempo_bfs);

    fclose(saida);
}

int main(int argc, char *argv[])
{
    if (argc < 2 || argc > 5) {
        fprintf(stderr, "uso: %s <grafo.csr.bin> [origem=0] [repeticoes=1] [csv=%s]\n",
                argv[0], ARQUIVO_SAIDA);
        return EXIT_FAILURE;
    }

    const char *nome_grafo = argv[1];
    long origem_l = VERTICE_ORIGEM;
    long repeticoes_l = 1;
    if (argc >= 3 && !lerInteiro(argv[2], 0, INT32_MAX, &origem_l)) {
        fprintf(stderr, "origem invalida: %s\n", argv[2]);
        return EXIT_FAILURE;
    }
    if (argc >= 4 && !lerInteiro(argv[3], 1, INT_MAX, &repeticoes_l)) {
        fprintf(stderr, "repeticoes invalidas: %s\n", argv[3]);
        return EXIT_FAILURE;
    }
    const char *caminho_csv = argc >= 5 ? argv[4] : ARQUIVO_SAIDA;

    // Leitura do binario (tempo de carga)
    double inicio_carga = agora();

    FILE *arquivo = fopen(nome_grafo, "rb");
    Cabecalho cabecalho;

    if (arquivo == NULL || !checarArquivo(arquivo, &cabecalho)) {
        if (arquivo != NULL) fclose(arquivo);
        fprintf(stderr, "%s: arquivo inexistente ou invalido\n", nome_grafo);
        return EXIT_FAILURE;
    }

    int32_t num_vertices = (int32_t)cabecalho.num_vertices;
    int64_t num_arcos = cabecalho.num_arcos;
    int32_t origem = (int32_t)origem_l;
    int repeticoes = (int)repeticoes_l;

    if (origem >= num_vertices) {
        fclose(arquivo);
        fprintf(stderr, "origem %d fora dos limites [0, %d)\n", origem, num_vertices);
        return EXIT_FAILURE;
    }

    int64_t *inicio_vizinhos = malloc((size_t)(num_vertices + 1) * sizeof(int64_t));
    int32_t *vizinhos = malloc((size_t)(num_arcos ? num_arcos : 1) * sizeof(int32_t));
    int32_t *nivel_do_vertice = malloc((size_t)num_vertices * sizeof(int32_t));
    int32_t *fila = malloc((size_t)num_vertices * sizeof(int32_t));

    if (inicio_vizinhos == NULL || vizinhos == NULL || nivel_do_vertice == NULL || fila == NULL) {
        fclose(arquivo);
        fprintf(stderr, "Erro de alocacao\n");
        return EXIT_FAILURE;
    }

    if (fread(inicio_vizinhos, sizeof(int64_t), (size_t)num_vertices + 1, arquivo) != (size_t)num_vertices + 1 ||
        (num_arcos > 0 && fread(vizinhos, sizeof(int32_t), (size_t)num_arcos, arquivo) != (size_t)num_arcos)) {
        fclose(arquivo);
        fprintf(stderr, "%s: erro de leitura\n", nome_grafo);
        return EXIT_FAILURE;
    }

    fclose(arquivo);

    double tempo_carga = agora() - inicio_carga;

    // Aquecimento (fora do tempo medido)
    for (int32_t vertice = 0; vertice < num_vertices; vertice++) {
        nivel_do_vertice[vertice] = NAO_VISITADO;
    }
    int32_t alcancados = 0;
    int niveis = processarGrafoSequencialOrigem(inicio_vizinhos, vizinhos, origem,
                                                nivel_do_vertice, fila, &alcancados);

    double soma_bfs = 0.0;
    for (int rep = 1; rep <= repeticoes; rep++) {
        for (int32_t vertice = 0; vertice < num_vertices; vertice++) {
            nivel_do_vertice[vertice] = NAO_VISITADO;
        }

        double inicio_bfs = agora();
        niveis = processarGrafoSequencialOrigem(inicio_vizinhos, vizinhos, origem,
                                               nivel_do_vertice, fila, &alcancados);
        double tempo_bfs = agora() - inicio_bfs;
        soma_bfs += tempo_bfs;

        gerarOutput(caminho_csv, nome_grafo, &cabecalho, origem, rep,
                    alcancados, niveis, tempo_carga, tempo_bfs);
    }

    printf("%s | origem = %d | alcancados = %d de %d | niveis = %d | carga = %.3f s | BFS = %.6f s (media de %d execucoes)\n",
           nome_grafo, origem, alcancados, num_vertices, niveis, tempo_carga,
           soma_bfs / repeticoes, repeticoes);

    free(inicio_vizinhos);
    free(vizinhos);
    free(nivel_do_vertice);
    free(fila);

    return EXIT_SUCCESS;
}
