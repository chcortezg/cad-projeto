# cad-projeto

Projeto desenvolvido em grupo para o trabalho final da terceira unidade da disciplina de Computação de Alto Desempenho do Bacharelado em Tecnologia da Informação do IMD/UFRN, no período 2026.2.

Este projeto implementa e compara diferentes versões da Busca em Largura (BFS) em grafos reais, utilizando processamento sequencial, CPU paralela e GPU.

## Estrutura do projeto

- `datasets/`: grafos de entrada e pré-processador.
- `src/sequencial.c`: implementação sequencial da BFS.
- `src/paralelo-mpi-openmp.c`: implementação híbrida com MPI e OpenMP.
- `src/cuda/bfs.cu`: implementação CUDA simples.
- `src/cuda/bfs_frontier.cu`: implementação CUDA com fronteira.
- `src/openmp/bfs_openmp_gpu.c`: implementação com OpenMP offloading para GPU.
- `src/cuda/script.sh`: script Slurm para as versões CUDA.
- `src/openmp/script.sh`: script Slurm para a versão OpenMP GPU.
- `scripts/gerar_graficos.py`: geração dos gráficos e resumos a partir dos resultados.
- `resultados/`: arquivos CSV coletados e gráficos gerados.
- `tests/`: testes de correção e esforço.

## Pré-processamento dos grafos

Os programas usam grafos convertidos pelo pré-processador para o formato binário CSR `BFSCSR1`.

O formato contém:

- cabeçalho com número de vértices e arcos;
- vetor de offsets dos vértices;
- vetor de vizinhos;
- indicação de grafo direcionado ou não direcionado.

O pré-processador permite criar os grafos oficiais:

```bash
make compilar
make preprocess
```

Os arquivos gerados são:

```text
datasets/roadNet-CA.csr.bin
datasets/soc-LiveJournal1.csr.bin
datasets/soc-LiveJournal1-dirigido.csr.bin
datasets/com-orkut.ungraph.csr.bin
```

Os grafos selecionados são:

- `roadNet-CA`: não direcionado;
- `soc-LiveJournal1`: direcionado e não direcionado;
- `com-orkut.ungraph`: não direcionado.

Mais informações estão em [`datasets/README.mkd`](datasets/README.mkd).

## Implementação sequencial

A versão sequencial utiliza fila e realiza a BFS a partir da origem:

```bash
make sequencial
./outputs/sequencial datasets/roadNet-CA.csr.bin
```

Execução com origem, repetições e arquivo de resultados:

```bash
./outputs/sequencial datasets/roadNet-CA.csr.bin 0 10 resultados/sequencial.csv
```

Uso:

```text
sequencial <grafo.csr.bin> [origem=0] [repeticoes=1] [csv=sequencial.csv]
```

A implementação inicializa vértices não alcançados com `-1` e marca cada vértice alcançado com seu nível a partir da origem.

## BFS MPI + OpenMP

A implementação híbrida em `src/paralelo-mpi-openmp.c` combina:

- MPI para distribuir vértices entre processos;
- OpenMP para explorar a fronteira local em paralelo;
- buffers privados para cada thread;
- `MPI_Alltoallv` para encaminhar descobertas ao processo responsável;
- `MPI_Allreduce` para determinar se ainda existe trabalho global.

Cada processo recebe uma faixa de vértices. Threads OpenMP percorrem a fronteira atual e enviam os vizinhos encontrados para os processos donos desses vértices. O processo responsável remove duplicatas e registra o nível da primeira descoberta.

### Compilar e executar localmente

Requisitos: compilador C com OpenMP, MPI e Python 3.

```bash
make mpi-openmp
make compilar
./datasets/preprocessador tests/dados/exemplo.txt outputs/exemplo.csr.bin dirigido
OMP_NUM_THREADS=2 mpirun -np 2 --bind-to none ./outputs/mpi-openmp outputs/exemplo.csr.bin 0 --validar --distancias outputs/distancias.csv --csv outputs/metricas.csv
```

Uso:

```text
mpi-openmp <grafo.csr.bin> [origem] [--validar] [--distancias arquivo.csv] [--csv metricas.csv]
```

A origem padrão é `0`. O parâmetro `--validar` compara o resultado com uma BFS sequencial fora do tempo medido. `--distancias` grava o vetor de distâncias e `--csv` registra as métricas.

O tempo da BFS inclui computação local e comunicação. A leitura do grafo, a inicialização das distâncias, a coleta final e a validação ficam fora do tempo medido.

## Implementações CUDA

O projeto possui duas versões CUDA:

### CUDA simples

`src/cuda/bfs.cu`

- distribui os vértices da GPU por blocos e threads;
- um thread verifica os vértices pertencentes ao nível atual;
- os vizinhos não visitados recebem o próximo nível;
- não mantém uma estrutura explícita da próxima fronteira.

Exemplo de compilação:

```bash
nvcc -O3 \
  -gencode arch=compute_70,code=sm_70 \
  -gencode arch=compute_80,code=sm_80 \
  -gencode arch=compute_90,code=sm_90 \
  src/cuda/bfs.cu -o outputs/bfs-cuda
```

### CUDA com fronteira

`src/cuda/bfs_frontier.cu`

- usa uma lista contendo somente os vértices da fronteira atual;
- um thread processa um vértice da fronteira;
- `atomicCAS` garante que apenas uma thread descubra cada vértice;
- `atomicAdd` reserva posições na próxima fronteira.

Exemplo de compilação:

```bash
nvcc -O3 \
  -gencode arch=compute_70,code=sm_70 \
  -gencode arch=compute_80,code=sm_80 \
  -gencode arch=compute_90,code=sm_90 \
  src/cuda/bfs_frontier.cu -o outputs/bfs-cuda-fronteira
```

Uso das duas versões:

```text
bfs <grafo.csr.bin> [origem=0] [repeticoes=5] [csv=resultados.csv] [--validar]
bfs_frontier <grafo.csr.bin> [origem=0] [repeticoes=5] [csv=resultados.csv] [--validar]
```

Exemplo:

```bash
./outputs/bfs-cuda datasets/roadNet-CA.csr.bin 0 10 resultados/cuda.csv --validar
./outputs/bfs-cuda-fronteira datasets/roadNet-CA.csr.bin 0 10 resultados/cuda.csv --validar
```

As versões CUDA registram carga, cópia H2D, tempo da BFS, cópia D2H e validação.

## BFS OpenMP com GPU

A implementação em `src/openmp/bfs_openmp_gpu.c` usa diretivas de offloading do OpenMP:

```text
#pragma omp target teams distribute parallel for
```

A BFS ocorre por níveis em duas etapas:

1. as threads da GPU expandem a fronteira atual e marcam candidatos;
2. os candidatos ainda não visitados recebem o próximo nível e formam a próxima fronteira.

A marcação concorrente usa escrita atômica:

```text
#pragma omp atomic write
```

Compilar e executar localmente:

```bash
make openmp-offload
./outputs/bfs-openmp-gpu outputs/exemplo.csr.bin 0 --validar --distancias outputs/distancias-openmp-gpu.csv
make test-openmp-offload
```

O compilador e as flags podem ser alterados:

```bash
OPENMP_OFFLOAD_CC=nvc OPENMP_OFFLOAD_FLAGS="-O3 -mp=gpu -Minfo=mp" make openmp-offload
```

A implementação informa se executou em `GPU` ou em `host (fallback)`. Para medições oficiais em GPU, o script Slurm utiliza `--exigir-gpu`.

## Testes

Testar MPI + OpenMP:

```bash
make test-mpi-openmp
make test-mpi-openmp-stress
```

Testar a versão OpenMP GPU:

```bash
make test-openmp-offload
```

Os testes cobrem:

- grafos com duplicatas e ciclos;
- componentes desconectados;
- origens diferentes de zero;
- processos sem vértices;
- entradas inválidas;
- grafos com 50 mil vértices;
- caminhos com milhares de níveis.

## Execução no NPAD com Slurm

### MPI + OpenMP

A execução deve alinhar processos MPI, threads OpenMP e cores físicos:

```bash
module load compilers/gnu/14.2.0
make -B mpi-openmp

export OMP_NUM_THREADS="$SLURM_CPUS_PER_TASK"
export OMP_PLACES=cores
export OMP_PROC_BIND=close

mpirun -np "$SLURM_NTASKS" --map-by "slot:PE=$OMP_NUM_THREADS" --bind-to core ./outputs/mpi-openmp datasets/roadNet-CA.csr.bin 0 --validar
```

Em testes no NPAD com GCC 14.2.0 e Open MPI 4.1.6, a implementação passou em 287 testes de correção e seis testes de esforço. Para o RoadNet-CA, as 1.965.206 distâncias coincidiram com a referência sequencial em oito combinações de processos e threads.

Esses testes verificam correção e não estabelecem isoladamente speedup ou escalabilidade.

### CUDA

O script [`src/cuda/script.sh`](src/cuda/script.sh) compila e executa as duas versões CUDA nos quatro grafos:

```bash
sbatch src/cuda/script.sh
sbatch -p gpu-8-v100 src/cuda/script.sh
```

Exemplo com configuração personalizada:

```bash
GRAFOS="datasets/roadNet-CA.csr.bin" ORIGEM=0 REPS=10 CSV=outputs/resultados_cuda.csv sbatch -p gpu-8-v100 src/cuda/script.sh
```

### OpenMP GPU

O script [`src/openmp/script.sh`](src/openmp/script.sh) usa o compilador com suporte a OpenMP target:

```bash
sbatch src/openmp/script.sh
```

Com o NVHPC no NPAD:

```bash
OPENMP_OFFLOAD_CC=nvc OPENMP_OFFLOAD_FLAGS="-O3 -mp=gpu -Minfo=mp" sbatch -p gpu-4-a100 src/openmp/script.sh
```

## Resultados e gráficos

Os resultados coletados estão em:

- `resultados/sequencial.csv`;
- `resultados/mpi_openmp.csv`;
- `resultados/cuda.csv`;
- `resultados/openmp_gpu.csv`.

O script `scripts/gerar_graficos.py` gera os gráficos comparativos e resumos em `resultados/graficos/`:

```bash
python3 -m pip install matplotlib numpy
python3 scripts/gerar_graficos.py
```

Os resultados incluem:

- comparação geral de tempo da BFS;
- speedup em relação à versão sequencial;
- decomposição de transferências H2D/D2H;
- trade-off entre processos MPI e threads OpenMP;
- escalabilidade em um nó;
- escalabilidade multi-nó;
- resumo em CSV e Markdown.

## Limitações e cuidados

- A divisão por vértices não garante equilíbrio de arestas.
- Grafos com grande variação de grau podem gerar desequilíbrio.
- As implementações MPI dependem da disponibilidade de uma implementação MPI compatível.
- O ambiente OpenMP GPU pode fazer fallback para execução no host.
- Na GPU, o custo total pode incluir carga, cópia H2D, processamento e cópia D2H.
- Os testes de correção não substituem os experimentos de desempenho.
