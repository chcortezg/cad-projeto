// BFS por niveis em GPU (CUDA) com fronteira, grafo em CSR.
// Uso: ./bfs_frontier grafo.txt [origem=0] [repeticoes=5] [direcionado=0] [csv=resultados.csv]
// Aceita lista de arestas (SNAP) e Matrix Market (.mtx).
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>
#include <algorithm>
#include <cuda_runtime.h>

#define CK(x) do { cudaError_t e = (x); if (e != cudaSuccess) { \
    fprintf(stderr, "%s:%d %s\n", __FILE__, __LINE__, cudaGetErrorString(e)); exit(1); } } while (0)

// Um thread por vertice da fronteira (so os do nivel atual).
// atomicCAS garante que so um thread "ganha" cada vizinho, e atomicAdd reserva a posicao na proxima lista.
__global__ void bfs_frontier(const int* rowptr, const int* col, int* dist,
                             const int* frontier, int fsize,
                             int* next, int* next_size, int level) {
    int i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i >= fsize) return;
    int v = frontier[i];
    for (int e = rowptr[v]; e < rowptr[v + 1]; e++) {
        int u = col[e];
        if (atomicCAS(&dist[u], -1, level + 1) == -1) {
            int pos = atomicAdd(next_size, 1);
            next[pos] = u;
        }
    }
}

// Le o arquivo e monta o CSR (rowptr: inicio da lista de vizinhos de cada vertice; col: os vizinhos).
static void read_graph(const char* path, bool directed, int& n,
                       std::vector<int>& rowptr, std::vector<int>& col) {
    FILE* f = fopen(path, "r");
    if (!f) { perror("abrir arquivo"); exit(1); }
    bool mtx = strstr(path, ".mtx") != nullptr;
    std::vector<int> src, dst;
    char line[256];
    bool header_done = !mtx;  // no .mtx a primeira linha sem comentario e o cabecalho
    int maxid = -1;
    while (fgets(line, sizeof line, f)) {
        if (line[0] == '#' || line[0] == '%') continue;
        if (!header_done) { header_done = true; continue; }
        int a, b;
        if (sscanf(line, "%d %d", &a, &b) != 2) continue;
        if (mtx) { a--; b--; }  // .mtx comeca em 1
        src.push_back(a); dst.push_back(b);
        maxid = std::max(maxid, std::max(a, b));
    }
    fclose(f);
    n = maxid + 1;
    size_t m = src.size();

    rowptr.assign(n + 1, 0);
    for (size_t i = 0; i < m; i++) {
        rowptr[src[i] + 1]++;
        if (!directed) rowptr[dst[i] + 1]++;
    }
    for (int v = 0; v < n; v++) rowptr[v + 1] += rowptr[v];
    col.resize(rowptr[n]);
    std::vector<int> pos(rowptr.begin(), rowptr.end() - 1);
    for (size_t i = 0; i < m; i++) {
        col[pos[src[i]]++] = dst[i];
        if (!directed) col[pos[dst[i]]++] = src[i];
    }
}

// Abre o CSV em modo acrescentar; escreve o cabecalho se o arquivo estiver vazio.
static FILE* open_csv(const char* path) {
    FILE* f = fopen(path, "a");
    if (!f) { perror("abrir csv"); exit(1); }
    fseek(f, 0, SEEK_END);
    if (ftell(f) == 0)
        fprintf(f, "grafo,versao,gpu,origem,repeticao,niveis,alcancados,tempo_bfs_s,tempo_copia_s\n");
    return f;
}

int main(int argc, char** argv) {
    if (argc < 2) { fprintf(stderr, "uso: %s grafo [origem] [reps] [direcionado]\n", argv[0]); return 1; }
    int source = argc > 2 ? atoi(argv[2]) : 0;
    int reps = argc > 3 ? atoi(argv[3]) : 5;
    bool directed = argc > 4 ? atoi(argv[4]) != 0 : false;
    const char* csv_path = argc > 5 ? argv[5] : "resultados.csv";

    int n;
    std::vector<int> h_rowptr, h_col;
    read_graph(argv[1], directed, n, h_rowptr, h_col);
    int m = h_col.size();

    cudaDeviceProp prop;
    CK(cudaGetDeviceProperties(&prop, 0));
    printf("GPU: %s | vertices: %d | arestas (CSR): %d\n", prop.name, n, m);

    CK(cudaFree(0));  // inicializa a GPU antes de medir a copia
    int *d_rowptr, *d_col, *d_dist, *d_fa, *d_fb, *d_size;
    CK(cudaMalloc(&d_rowptr, (n + 1) * sizeof(int)));
    CK(cudaMalloc(&d_col, (size_t)m * sizeof(int)));
    CK(cudaMalloc(&d_dist, n * sizeof(int)));
    CK(cudaMalloc(&d_fa, n * sizeof(int)));  // duas listas: fronteira atual e proxima
    CK(cudaMalloc(&d_fb, n * sizeof(int)));
    CK(cudaMalloc(&d_size, sizeof(int)));

    cudaEvent_t t0, t1;
    CK(cudaEventCreate(&t0)); CK(cudaEventCreate(&t1));

    // Tempo de copia do grafo para a GPU
    CK(cudaEventRecord(t0));
    CK(cudaMemcpy(d_rowptr, h_rowptr.data(), (n + 1) * sizeof(int), cudaMemcpyHostToDevice));
    CK(cudaMemcpy(d_col, h_col.data(), (size_t)m * sizeof(int), cudaMemcpyHostToDevice));
    CK(cudaEventRecord(t1)); CK(cudaEventSynchronize(t1));
    float copy_ms; CK(cudaEventElapsedTime(&copy_ms, t0, t1));
    printf("copia para GPU: %.3f ms\n", copy_ms);

    const int B = 256;
    std::vector<int> h_dist(n);

    // Uma BFS completa; devolve o tempo em ms e o numero de niveis
    auto run = [&](int& levels) -> float {
        CK(cudaMemset(d_dist, 0xFF, n * sizeof(int)));  // tudo = -1 (nao visitado)
        int zero = 0;
        CK(cudaMemcpy(d_dist + source, &zero, sizeof(int), cudaMemcpyHostToDevice));
        CK(cudaMemcpy(d_fa, &source, sizeof(int), cudaMemcpyHostToDevice));
        int *cur = d_fa, *nxt = d_fb;
        int fsize = 1, level = 0;
        CK(cudaEventRecord(t0));
        while (fsize > 0) {
            CK(cudaMemset(d_size, 0, sizeof(int)));
            int G = (fsize + B - 1) / B;
            bfs_frontier<<<G, B>>>(d_rowptr, d_col, d_dist, cur, fsize, nxt, d_size, level);
            CK(cudaMemcpy(&fsize, d_size, sizeof(int), cudaMemcpyDeviceToHost));
            std::swap(cur, nxt);
            if (fsize > 0) level++;
        }
        CK(cudaEventRecord(t1)); CK(cudaEventSynchronize(t1));
        float ms; CK(cudaEventElapsedTime(&ms, t0, t1));
        levels = level + 1;
        return ms;
    };

    int levels = 0, reached = 0;
    run(levels);  // aquecimento (nao medido)

    CK(cudaMemcpy(h_dist.data(), d_dist, n * sizeof(int), cudaMemcpyDeviceToHost));
    for (int v = 0; v < n; v++) if (h_dist[v] >= 0) reached++;

    const char* nome = strrchr(argv[1], '/');
    nome = nome ? nome + 1 : argv[1];
    FILE* csv = open_csv(csv_path);
    float total_ms = 0;
    for (int r = 0; r < reps; r++) {
        float ms = run(levels);
        total_ms += ms;
        fprintf(csv, "%s,fronteira,%s,%d,%d,%d,%d,%.6f,%.6f\n", nome, prop.name, source, r + 1,
                levels, reached, ms / 1000, copy_ms / 1000);
    }
    fclose(csv);

    printf("BFS (fronteira): %.3f ms (media de %d execucoes) | niveis: %d | alcancados: %d\n",
           total_ms / reps, reps, levels, reached);
    printf("resultados em: %s\n", csv_path);

    cudaFree(d_rowptr); cudaFree(d_col); cudaFree(d_dist);
    cudaFree(d_fa); cudaFree(d_fb); cudaFree(d_size);
    return 0;
}