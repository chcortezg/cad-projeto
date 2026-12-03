// BFS por niveis em GPU (CUDA) com fronteira, grafo em CSR binario (.csr.bin).
// Uso: ./bfs_frontier <grafo.csr.bin> [origem=0] [repeticoes=5] [csv=resultados.csv] [--validar]
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <climits>
#include <chrono>
#include <vector>
#include <queue>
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

// Um thread por vertice da fronteira (so os do nivel atual).
// atomicCAS garante que so um thread "ganha" cada vizinho, e atomicAdd reserva a posicao na proxima lista.
__global__ void bfs_frontier(const int64_t* rowptr, const int* col, int* dist,
                             const int* frontier, int fsize,
                             int* next, int* next_size, int level) {
    int i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i >= fsize) return;
    int v = frontier[i];
    for (int64_t e = rowptr[v]; e < rowptr[v + 1]; e++) {
        int u = col[e];
        if (atomicCAS(&dist[u], -1, level + 1) == -1) {
            int pos = atomicAdd(next_size, 1);
            next[pos] = u;
        }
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

static bool validar_sequencial(int n, int source, const std::vector<int64_t>& rowptr,
                               const std::vector<int>& col, const std::vector<int>& dist) {
    std::vector<int> ref(n, -1);
    std::queue<int> q;
    ref[source] = 0;
    q.push(source);
    while (!q.empty()) {
        int v = q.front();
        q.pop();
        for (int64_t e = rowptr[v]; e < rowptr[v + 1]; e++) {
            int u = col[e];
            if (ref[u] == -1) {
                ref[u] = ref[v] + 1;
                q.push(u);
            }
        }
    }
    for (int v = 0; v < n; v++) {
        if (ref[v] != dist[v]) {
            fprintf(stderr, "validacao falhou no vertice %d: esperado %d, obtido %d\n",
                    v, ref[v], dist[v]);
            return false;
        }
    }
    return true;
}

static void write_csv_quoted(FILE* f, const char* s) {
    fputc('"', f);
    for (; *s; s++) {
        if (*s == '"') fputc('"', f);
        fputc(*s, f);
    }
    fputc('"', f);
}

// Abre o CSV em modo acrescentar; escreve o cabecalho se o arquivo estiver vazio.
static FILE* open_csv(const char* path) {
    const char* header =
        "versao,grafo,dirigido,n_vertices,m_arcos,gpu,fonte,repeticao,"
        "alcancados,niveis,tempo_carga_s,tempo_copia_h2d_s,tempo_bfs_s,tempo_copia_d2h_s\n";
    FILE* f = fopen(path, "a+");
    if (!f) { perror("abrir csv"); exit(1); }
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    if (sz == 0) {
        fprintf(f, "%s", header);
    } else {
        char line[256];
        fseek(f, 0, SEEK_SET);
        if (!fgets(line, sizeof line, f) || strcmp(line, header) != 0) {
            fprintf(stderr, "CSV existente tem cabecalho incompativel: %s\n", path);
            fclose(f);
            exit(1);
        }
        fseek(f, 0, SEEK_END);
    }
    return f;
}

int main(int argc, char** argv) {
    if (argc < 2) {
        fprintf(stderr, "uso: %s <grafo.csr.bin> [origem=0] [repeticoes=5] [csv=resultados.csv] [--validar]\n", argv[0]);
        return 1;
    }

    bool validar = false;
    std::vector<const char*> pos;
    for (int i = 2; i < argc; i++) {
        if (strcmp(argv[i], "--validar") == 0 && !validar) {
            validar = true;
        } else if (argv[i][0] != '-' && pos.size() < 3) {
            pos.push_back(argv[i]);
        } else {
            fprintf(stderr, "argumento invalido: %s\n", argv[i]);
            return 1;
        }
    }

    int source = pos.size() > 0 ? atoi(pos[0]) : 0;
    int reps = pos.size() > 1 ? atoi(pos[1]) : 5;
    const char* csv_path = pos.size() > 2 ? pos[2] : "resultados.csv";

    CabecalhoCSR h;
    std::vector<int64_t> h_rowptr;
    std::vector<int> h_col;
    auto carga_ini = std::chrono::steady_clock::now();
    read_csr_bin(argv[1], h, h_rowptr, h_col);
    double carga_s = std::chrono::duration<double>(std::chrono::steady_clock::now() - carga_ini).count();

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
    printf("GPU: %s | grafo: %s | dirigido: %d | vertices: %d | arcos (CSR): %lld\n",
           prop.name, argv[1], directed, n, (long long)m);

    CK(cudaFree(0));  // inicializa a GPU antes de medir a copia
    int64_t *d_rowptr;
    int *d_col, *d_dist, *d_fa, *d_fb, *d_size;
    CK(cudaMalloc(&d_rowptr, (size_t)(n + 1) * sizeof(int64_t)));
    CK(cudaMalloc(&d_col, std::max<size_t>(1, (size_t)m) * sizeof(int)));
    CK(cudaMalloc(&d_dist, (size_t)n * sizeof(int)));
    CK(cudaMalloc(&d_fa, (size_t)n * sizeof(int)));  // duas listas: fronteira atual e proxima
    CK(cudaMalloc(&d_fb, (size_t)n * sizeof(int)));
    CK(cudaMalloc(&d_size, sizeof(int)));

    cudaEvent_t t0, t1;
    CK(cudaEventCreate(&t0)); CK(cudaEventCreate(&t1));

    // Tempo de copia do grafo para a GPU (H2D)
    CK(cudaEventRecord(t0));
    CK(cudaMemcpy(d_rowptr, h_rowptr.data(), (size_t)(n + 1) * sizeof(int64_t), cudaMemcpyHostToDevice));
    if (m > 0) {
        CK(cudaMemcpy(d_col, h_col.data(), (size_t)m * sizeof(int), cudaMemcpyHostToDevice));
    }
    CK(cudaEventRecord(t1)); CK(cudaEventSynchronize(t1));
    float copy_h2d_ms; CK(cudaEventElapsedTime(&copy_h2d_ms, t0, t1));

    const int B = 256;
    std::vector<int> h_dist(n);

    // Uma BFS completa; devolve o tempo em ms e o numero de niveis
    auto run = [&](int& levels) -> float {
        CK(cudaMemset(d_dist, 0xFF, (size_t)n * sizeof(int)));  // tudo = -1 (nao visitado)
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
            CK(cudaGetLastError());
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

    std::vector<float> bfs_ms(reps);
    float total_ms = 0;
    for (int r = 0; r < reps; r++) {
        bfs_ms[r] = run(levels);
        total_ms += bfs_ms[r];
    }

    // Tempo de copia das distancias da GPU para o host (D2H)
    CK(cudaEventRecord(t0));
    CK(cudaMemcpy(h_dist.data(), d_dist, (size_t)n * sizeof(int), cudaMemcpyDeviceToHost));
    CK(cudaEventRecord(t1)); CK(cudaEventSynchronize(t1));
    float copy_d2h_ms; CK(cudaEventElapsedTime(&copy_d2h_ms, t0, t1));

    for (int v = 0; v < n; v++) if (h_dist[v] >= 0) reached++;

    double media_bfs_s = (total_ms / reps) / 1000.0;
    double copy_h2d_s = copy_h2d_ms / 1000.0;
    double copy_d2h_s = copy_d2h_ms / 1000.0;

    printf("carga: %.6f s | copia H2D: %.6f s | BFS (fronteira): %.6f s (media de %d execucoes) | "
           "copia D2H: %.6f s | niveis: %d | alcancados: %d\n",
           carga_s, copy_h2d_s, media_bfs_s, reps, copy_d2h_s, levels, reached);

    if (validar) {
        if (!validar_sequencial(n, source, h_rowptr, h_col, h_dist)) {
            cudaFree(d_rowptr); cudaFree(d_col); cudaFree(d_dist);
            cudaFree(d_fa); cudaFree(d_fb); cudaFree(d_size);
            return 1;
        }
        printf("validacao: OK\n");
    }

    FILE* csv = open_csv(csv_path);
    for (int r = 0; r < reps; r++) {
        fprintf(csv, "cuda-fronteira,");
        write_csv_quoted(csv, argv[1]);
        fprintf(csv, ",%d,%d,%lld,", directed, n, (long long)m);
        write_csv_quoted(csv, prop.name);
        fprintf(csv, ",%d,%d,%d,%d,%.6f,%.6f,%.9f,%.6f\n",
                source, r + 1, reached, levels,
                carga_s, copy_h2d_s, bfs_ms[r] / 1000.0, copy_d2h_s);
    }
    fclose(csv);
    printf("resultados em: %s\n", csv_path);

    cudaEventDestroy(t0); cudaEventDestroy(t1);
    cudaFree(d_rowptr); cudaFree(d_col); cudaFree(d_dist);
    cudaFree(d_fa); cudaFree(d_fb); cudaFree(d_size);
    return 0;
}
