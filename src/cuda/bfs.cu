// BFS por niveis em GPU (CUDA), grafo em CSR binario (.csr.bin).
// Uso: ./bfs <grafo.csr.bin> [origem=0] [repeticoes=5] [csv=resultados.csv]
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <climits>
#include <vector>
#include <algorithm>
#include <cuda_runtime.h>

#define CK(x) do { cudaError_t e = (x); if (e != cudaSuccess) { \
    fprintf(stderr, "%s:%d %s\n", __FILE__, __LINE__, cudaGetErrorString(e)); exit(1); } } while (0)

struct CabecalhoCSR {
    char     magic[8];
    uint32_t versao;
    uint32_t flags;
    int64_t  n;
    int64_t  m;
};
static_assert(sizeof(CabecalhoCSR) == 32, "cabecalho CSR deve ter 32 bytes");
static_assert(sizeof(int) == sizeof(int32_t), "int deve ter 32 bits");

// Um thread por vertice: se o vertice esta no nivel atual, marca os vizinhos nao visitados.
__global__ void bfs_level(int n, const int64_t* rowptr, const int* col,
                          int* dist, int level, int* changed) {
    int v = blockIdx.x * blockDim.x + threadIdx.x;
    if (v >= n || dist[v] != level) return;
    for (int64_t i = rowptr[v]; i < rowptr[v + 1]; i++) {
        int u = col[i];
        if (dist[u] == -1) { dist[u] = level + 1; *changed = 1; }  // varios threads escrevem o mesmo valor, sem problema
    }
}

// Le o arquivo CSR binario gerado pelo preprocessador.
static void read_csr_bin(const char* path, CabecalhoCSR& h,
                         std::vector<int64_t>& rowptr, std::vector<int>& col) {
    FILE* f = fopen(path, "rb");
    if (!f) { perror("abrir arquivo"); exit(1); }
    if (fread(&h, sizeof(h), 1, f) != 1 ||
        memcmp(h.magic, "BFSCSR1", 8) != 0 || h.versao != 1 ||
        h.flags > 1 || h.n <= 0 || h.n > INT32_MAX || h.m < 0) {
        fprintf(stderr, "cabecalho CSR invalido: %s\n", path);
        fclose(f);
        exit(1);
    }

    rowptr.resize((size_t)h.n + 1);
    col.resize((size_t)h.m);

    if (fread(rowptr.data(), sizeof(int64_t), (size_t)h.n + 1, f) != (size_t)h.n + 1 ||
        (h.m > 0 && fread(col.data(), sizeof(int32_t), (size_t)h.m, f) != (size_t)h.m) ||
        fgetc(f) != EOF) {
        fprintf(stderr, "erro ou tamanho inesperado ao ler CSR: %s\n", path);
        fclose(f);
        exit(1);
    }
    fclose(f);

    if (rowptr[0] != 0 || rowptr[(size_t)h.n] != h.m) {
        fprintf(stderr, "offsets CSR invalidos: %s\n", path);
        exit(1);
    }
    for (int64_t i = 1; i <= h.n; i++) {
        if (rowptr[i] < rowptr[i - 1]) {
            fprintf(stderr, "offsets CSR nao monotonicos: %s\n", path);
            exit(1);
        }
    }
    for (int64_t i = 0; i < h.m; i++) {
        if (col[i] < 0 || col[i] >= h.n) {
            fprintf(stderr, "vizinho fora dos limites no CSR: %s\n", path);
            exit(1);
        }
    }
}

// Abre o CSV em modo acrescentar; escreve o cabecalho se o arquivo estiver vazio.
static FILE* open_csv(const char* path) {
    FILE* f = fopen(path, "a");
    if (!f) { perror("abrir csv"); exit(1); }
    fseek(f, 0, SEEK_END);
    if (ftell(f) == 0)
        fprintf(f, "grafo,versao,dirigido,n_vertices,m_arcos,gpu,origem,repeticao,niveis,alcancados,tempo_bfs_s,tempo_copia_s\n");
    return f;
}

int main(int argc, char** argv) {
    if (argc < 2) {
        fprintf(stderr, "uso: %s <grafo.csr.bin> [origem=0] [repeticoes=5] [csv=resultados.csv]\n", argv[0]);
        return 1;
    }
    int source = argc > 2 ? atoi(argv[2]) : 0;
    int reps = argc > 3 ? atoi(argv[3]) : 5;
    const char* csv_path = argc > 4 ? argv[4] : "resultados.csv";

    CabecalhoCSR h;
    std::vector<int64_t> h_rowptr;
    std::vector<int> h_col;
    read_csr_bin(argv[1], h, h_rowptr, h_col);

    int n = (int)h.n;
    int64_t m = h.m;
    int directed = !(h.flags & 1);
    if (source < 0 || source >= n) {
        fprintf(stderr, "origem %d fora dos limites [0, %d)\n", source, n);
        return 1;
    }
    if (reps <= 0) {
        fprintf(stderr, "repeticoes deve ser > 0\n");
        return 1;
    }

    cudaDeviceProp prop;
    CK(cudaGetDeviceProperties(&prop, 0));
    const char* nome = strrchr(argv[1], '/');
    nome = nome ? nome + 1 : argv[1];
    printf("GPU: %s | grafo: %s | dirigido: %d | vertices: %d | arcos (CSR): %lld\n",
           prop.name, nome, directed, n, (long long)m);

    CK(cudaFree(0));  // inicializa a GPU antes de medir a copia
    int64_t *d_rowptr;
    int *d_col, *d_dist, *d_changed;
    CK(cudaMalloc(&d_rowptr, (size_t)(n + 1) * sizeof(int64_t)));
    CK(cudaMalloc(&d_col, std::max<size_t>(1, (size_t)m) * sizeof(int)));
    CK(cudaMalloc(&d_dist, (size_t)n * sizeof(int)));
    CK(cudaMalloc(&d_changed, sizeof(int)));

    cudaEvent_t t0, t1;
    CK(cudaEventCreate(&t0)); CK(cudaEventCreate(&t1));

    // Tempo de copia do grafo para a GPU
    CK(cudaEventRecord(t0));
    CK(cudaMemcpy(d_rowptr, h_rowptr.data(), (size_t)(n + 1) * sizeof(int64_t), cudaMemcpyHostToDevice));
    if (m > 0) {
        CK(cudaMemcpy(d_col, h_col.data(), (size_t)m * sizeof(int), cudaMemcpyHostToDevice));
    }
    CK(cudaEventRecord(t1)); CK(cudaEventSynchronize(t1));
    float copy_ms; CK(cudaEventElapsedTime(&copy_ms, t0, t1));
    printf("copia para GPU: %.3f ms\n", copy_ms);

    const int B = 256, G = (n + B - 1) / B;
    std::vector<int> h_dist(n);

    // Uma BFS completa; devolve o tempo em ms e o numero de niveis
    auto run = [&](int& levels) -> float {
        CK(cudaMemset(d_dist, 0xFF, (size_t)n * sizeof(int)));  // tudo = -1 (nao visitado)
        int zero = 0;
        CK(cudaMemcpy(d_dist + source, &zero, sizeof(int), cudaMemcpyHostToDevice));
        CK(cudaEventRecord(t0));
        int level = 0, changed = 1;
        while (changed) {
            changed = 0;
            CK(cudaMemcpy(d_changed, &changed, sizeof(int), cudaMemcpyHostToDevice));
            bfs_level<<<G, B>>>(n, d_rowptr, d_col, d_dist, level, d_changed);
            CK(cudaGetLastError());
            CK(cudaMemcpy(&changed, d_changed, sizeof(int), cudaMemcpyDeviceToHost));
            if (changed) level++;
        }
        CK(cudaEventRecord(t1)); CK(cudaEventSynchronize(t1));
        float ms; CK(cudaEventElapsedTime(&ms, t0, t1));
        levels = level + 1;
        return ms;
    };

    int levels = 0, reached = 0;
    run(levels);  // aquecimento (nao medido)

    CK(cudaMemcpy(h_dist.data(), d_dist, (size_t)n * sizeof(int), cudaMemcpyDeviceToHost));
    for (int v = 0; v < n; v++) if (h_dist[v] >= 0) reached++;

    FILE* csv = open_csv(csv_path);
    float total_ms = 0;
    for (int r = 0; r < reps; r++) {
        float ms = run(levels);
        total_ms += ms;
        fprintf(csv, "%s,simples,%d,%d,%lld,%s,%d,%d,%d,%d,%.6f,%.6f\n",
                nome, directed, n, (long long)m, prop.name, source, r + 1,
                levels, reached, ms / 1000, copy_ms / 1000);
    }
    fclose(csv);

    printf("BFS (simples): %.3f ms (media de %d execucoes) | niveis: %d | alcancados: %d\n",
           total_ms / reps, reps, levels, reached);
    printf("resultados em: %s\n", csv_path);

    cudaFree(d_rowptr); cudaFree(d_col); cudaFree(d_dist); cudaFree(d_changed);
    return 0;
}
