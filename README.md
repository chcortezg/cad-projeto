# cad-projeto
Projeto desenvolvido em grupo para o trabalho final da terceira unidade da disciplina de Computação de Alto Desempenho do Bacharelado em Tecnologia da Informação do IMD/UFRN, no período 2026.2.

## BFS MPI + OpenMP (CPU)

A implementação em `src/paralelo-mpi-openmp.c` distribui faixas de vértices entre
processos MPI. Threads OpenMP exploram a fronteira usando buffers próprios.
`MPI_Alltoallv` encaminha as descobertas ao dono de cada vértice, que descarta
duplicatas e registra a distância. `MPI_Allreduce` verifica se ainda há trabalho.

### Compilar e executar localmente

Requisitos: compilador C com OpenMP, MPI e Python 3 para os testes.

```bash
make mpi-openmp
make compilar
./datasets/preprocessador tests/dados/exemplo.txt outputs/exemplo.csr.bin dirigido
OMP_NUM_THREADS=2 mpirun -np 2 --bind-to none ./outputs/mpi-openmp outputs/exemplo.csr.bin 0 --validar --distancias outputs/distancias.csv --csv outputs/metricas.csv
```

O exemplo deve produzir as distâncias `0, 1, 1, 2, 3, -1`: cinco vértices
alcançados e quatro níveis, contando a origem. O binding desativado acima serve
ao teste local; a execução no cluster deve respeitar os cores alocados.

```text
mpi-openmp <grafo.csr.bin> [origem] [--validar] [--distancias arquivo.csv] [--csv metricas.csv]
```

A origem padrão é 0 e os inalcançáveis recebem -1. A entrada é o CSR binário do
pré-processador do projeto, com offsets de 64 bits e vizinhos de 32 bits. Como o
pré-processador renumera os IDs, a origem deve ser um índice do CSR. Todos os
processos precisam acessar o mesmo arquivo, que deve permanecer inalterado.

`--validar` compara todas as distâncias com uma BFS sequencial por fila em P0,
fora do tempo medido. Essa opção exige memória para o grafo completo nesse processo.
`--distancias` grava o vetor em CSV; `--csv` acrescenta uma linha de métricas.
Use arquivos distintos para entrada, distâncias e métricas, e um CSV por execução
simultânea. O tempo BFS é o máximo entre processos e inclui a comunicação.
Leitura, inicialização das distâncias, coleta final e validação ficam fora dele.
O tempo das coletivas já faz parte do tempo BFS e inclui espera por outros ranks.

### BFS OpenMP com offloading para GPU

A versão em `src/openmp/bfs_openmp_gpu.c` lê o mesmo CSR binário (`BFSCSR1`).
Ela expande a fronteira por níveis com `target teams`: uma etapa marca candidatos
com escrita atômica e outra remove duplicatas e atualiza as distâncias.

```bash
make openmp-offload
./outputs/bfs-openmp-gpu outputs/exemplo.csr.bin 0 --validar --distancias outputs/distancias-openmp-gpu.csv
make test-openmp-offload
```

O Makefile permite selecionar compilador e flags por `OPENMP_OFFLOAD_CC` e
`OPENMP_OFFLOAD_FLAGS`. A configuração padrão (`gcc -fopenmp`) é útil para
testes, mas pode executar no host em vez da GPU. Para medir offloading, use um
compilador configurado para o dispositivo do NPAD e confirme que a saída informa
`dispositivo: GPU`; `dispositivo: host (fallback)` indica que a GPU não foi usada.
As flags específicas devem corresponder ao compilador disponível no cluster.

### Testes de correção

```bash
make test-mpi-openmp
make test-mpi-openmp-stress
```

Os testes comparam todas as distâncias com uma referência Python e, para origem 0,
com a função sequencial existente da equipe. Cobrem duplicatas, ciclos,
componentes desconectados, origens diferentes de zero, processos sem vértices,
entradas inválidas, um grafo de 50 mil vértices e um caminho de 4.097 níveis.
As opções padrão do lançador são específicas do Open MPI e permitem sobrealocação
nos testes pequenos de correção. Podem ser ajustadas com `MPIEXEC` e `MPIEXEC_FLAGS`.

Para comparar externamente o exemplo com a função sequencial da equipe:

```bash
make outputs/referencia-sequencial
./outputs/referencia-sequencial outputs/exemplo.csr.bin > outputs/referencia.txt
python3 tests/comparar_distancias.py outputs/exemplo.csr.bin outputs/referencia.txt outputs/distancias.csv
```

### Execução no NPAD

Execute a BFS dentro de um job Slurm. A alocação deve definir processos com
`--ntasks`, threads com `--cpus-per-task` e cores físicos com `--hint=nomultithread`.
Dentro do job, com o mesmo ambiente MPI usado na compilação:

```bash
module load compilers/gnu/14.2.0
make -B mpi-openmp
export OMP_NUM_THREADS="$SLURM_CPUS_PER_TASK"
export OMP_PLACES=cores
export OMP_PROC_BIND=close
mpirun -np "$SLURM_NTASKS" --map-by "slot:PE=$OMP_NUM_THREADS" --bind-to core ./outputs/mpi-openmp datasets/roadNet-CA.csr.bin 0 --validar
```

Em 28/11/2026, a versão passou em 287 testes de correção e seis testes de esforço
no NPAD, com GCC 14.2.0 e Open MPI 4.1.6. No RoadNet-CA, as 1.965.206 distâncias
coincidiram com a função sequencial da equipe em oito combinações de processos e
threads. Também foram validadas duas outras origens e a execução em dois nós.
O teste entre nós usou TCP explicitamente; a configuração automática apresentou
avisos de OpenFabrics. O transporte deve ser conferido antes dos experimentos de
desempenho. Esses testes verificam correção e não estabelecem speedup ou escalabilidade.

A partição por vértices não garante equilíbrio de arestas. Os buffers dependem
das arestas examinadas no nível; contagens e deslocamentos da troca devem caber em
`INT_MAX`. A implementação detecta esse limite e não implementa troca em lotes.
