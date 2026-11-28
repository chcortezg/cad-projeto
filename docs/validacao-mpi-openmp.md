# Registro da validacao MPI + OpenMP

Data: 28/11/2026. Validacao local e no NPAD da implementacao de Carlos.

## Versao verificada

Arquivo: `src/paralelo-mpi-openmp.c`.

SHA-256:

```text
328bdd1455c694ccee1d6edda59f6443e2b84c1c142ec990eb4a65c1bd2033bc
```

Ambiente local: Linux x86_64, Intel Core i5-13420H, 12 CPUs logicas,
GCC 15.2.0 e Open MPI 5.0.10.
Os testes permitem sobrealocacao para cobrir p>n e diferentes combinacoes;
os tempos desses testes nao sao resultados de desempenho.

## Evidencias obtidas

| Verificacao | Resultado |
| --- | --- |
| Compilacao com -O2 -std=c11 -Wall -Wextra -Wpedantic -fopenmp | Sem avisos |
| Compilacao adicional com -Wconversion -Wshadow | Sem avisos |
| Analisador estatico GCC -fanalyzer | Sem avisos |
| Bateria normal final | 287 execucoes MPI aprovadas |
| UndefinedBehaviorSanitizer, matriz reduzida | 98 execucoes MPI aprovadas, sem diagnosticos do sanitizador |
| Grafo com 50.000 vertices e aproximadamente 450.000 arcos | Todas as distancias conferidas em tres configuracoes |
| Caminho com 4.097 vertices e niveis | Todas as distancias conferidas em tres configuracoes |
| Script Slurm | Sintaxe aprovada; execucao validada no NPAD, incluindo dois nos |
| git diff --check | Sem problemas de espacos |

A bateria normal inclui 21 grafos/origens em 12 configuracoes (252 execucoes),
31 rejeicoes esperadas de entradas, argumentos e saidas invalidas, e quatro
verificacoes de append/pipeline, totalizando 287 execucoes.
O sucesso dos testes de erro significa que a execucao falhou como esperado,
sem bloquear as outras instancias. Os logs fornecem o resumo executado.

As distancias foram comparadas integralmente com uma referencia Python e,
para origem 0, tambem com a funcao sequencial do colega. Na matriz de grafos e no
pipeline, utilizou-se adicionalmente `--validar`, que confere o resultado com uma BFS por fila
no processo 0, fora do tempo medido. A ordem de visita nao foi usada como criterio.

Os fontes sequencial, CUDA e do preprocessador permaneceram sem alteracoes.
O Makefile teve compilacao/testes da versao hibrida adicionados e os caminhos e
argumentos dos alvos sequenciais corrigidos.

## Reproduzir no computador local

Na raiz do repositorio:

```bash
make all compilar
make test-mpi-openmp > outputs/testes-mpi-openmp.log 2>&1
make test-mpi-openmp-stress > outputs/testes-mpi-openmp-stress.log 2>&1
mpicc -O1 -g -std=c11 -Wall -Wextra -Wpedantic -Wconversion -Wshadow -fopenmp -fsanitize=undefined -fno-sanitize-recover=all src/paralelo-mpi-openmp.c -o outputs/mpi-openmp-ubsan
BFS_PROGRAM=outputs/mpi-openmp-ubsan BFS_TEST_CONFIGS=1x1,2x4,5x2 UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1 python3 tests/test_mpi_openmp.py > outputs/testes-mpi-openmp-ubsan.log 2>&1
mpicc -O0 -std=c11 -Wall -Wextra -Wpedantic -Wconversion -Wshadow -fopenmp -fanalyzer -c src/paralelo-mpi-openmp.c -o /tmp/cad-mpi-analisador.o
bash -n scripts/mpi-openmp.slurm
git diff --check
```

No ambiente Codex, as execucoes MPI precisaram sair da restricao de sockets do
sandbox. Uma tentativa dentro dessa restricao falhou antes de executar a BFS;
as execucoes aprovadas acima ocorreram com MPI local funcionando normalmente.

## Validacao no NPAD

Apos autorizacao do usuario, o pacote foi transferido para a pasta isolada
`/home/chcgomes/cad-mpi-validacao-DwybRX`, na conta chcgomes. Os hashes do pacote
transferido e do fonte foram conferidos. O fonte verificado no NPAD tem o mesmo
SHA-256 registrado acima. Todas as execucoes MPI ocorreram pelo Slurm em nos de
calculo; os fontes foram compilados dentro dos jobs.

Ambiente: particao amd-512, modulo compilers/gnu/14.2.0, GCC 14.2.0,
Open MPI 4.1.6 e Python 3.6.8. Os nos consultados possuem dois hardware threads
por core; o Slurm usa select/cons_tres com CR_CPU_MEMORY e afinidade por threads.

| Job | Configuracao e resultado |
| --- | --- |
| 2297757 | Um no (r2n46), ate cinco processos e quatro threads por processo. Bateria normal: 287 testes aprovados. Esforco: seis testes aprovados. COMPLETED, ExitCode 0:0, 2 minutos. |
| 2297762 | Dois nos, quatro processos, duas threads por processo, sem hint de cores fisicos. MPI recusou o binding antes da BFS. FAILED, ExitCode 1:0. |
| 2297769 | Dois nos (r2n44 e r2n45), quatro processos, duas threads por processo e --hint=nomultithread. Seis distancias conferidas; um aquecimento e duas repeticoes gravadas. COMPLETED, ExitCode 0:0. Avisos de OpenFabrics registrados. |
| 2297772 | Mesma configuracao em dois nos, com transporte explicitamente ob1/self,vader,tcp. Seis distancias conferidas e uma repeticao gravada. COMPLETED, ExitCode 0:0, sem avisos de OpenFabrics. |

O grafo pequeno entre nos tem seis vertices e cinco arcos, com origem 0,
distancias `0,1,1,2,3,-1`, cinco vertices alcancados e quatro niveis.
Os bindings registrados mostram dois cores por rank, separados entre os ranks
de cada no. O relatorio OpenMP confirma duas threads por processo.

O script `scripts/mpi-openmp.slurm` foi corrigido para solicitar
`--hint=nomultithread`, preservando `--bind-to core`, `OMP_PLACES=cores` e
`OMP_PROC_BIND=close`. A selecao de TCP foi uma opcao explicita do ultimo teste;
nao foi imposta como transporte padrao para os experimentos.

O job 2297769 apresentou avisos de inicializacao de OpenFabrics no dispositivo
mlx5_0 e uma mensagem do ORTE ao agregar avisos. Apesar disso, concluiu e validou
as distancias. Uma consulta de ompi_info no no de login tambem encontrou falha ao
carregar componentes UCX por simbolo `ucm_test_external_events` indefinido.
Nao houve alteracao das bibliotecas ou da configuracao global do cluster.
O ultimo teste separou a correcao da aplicacao dessa questao do ambiente usando
TCP explicitamente. Isso nao comprova uso de InfiniBand nem desempenho dessa rede.

As evidencias locais estao em `outputs/npad/`: saidas `.out`, erros `.err`, CSVs dos
jobs aprovados em dois nos e `sacct.txt` com o estado oficial de todos os jobs.
Os CSVs do exemplo pequeno comprovam a gravacao das metricas; nao devem ser usados
para concluir ganho de desempenho ou comparar TCP com InfiniBand.

Para repetir a bateria no NPAD, dentro do repositorio:

```bash
sbatch -p amd-512 scripts/validar-mpi-openmp.slurm
```

## Limites da evidencia

Os testes locais e no NPAD comprovam a correcao nos casos executados, incluindo
comunicacao entre dois nos. Nao constituem uma analise de desempenho em SNAP,
escalabilidade forte/fraca, funcionamento de GPU ou speedup. Essas medicoes devem usar os dados e o protocolo
combinados com a equipe. O guia `docs/mpi-openmp.md` descreve os comandos, os escopos
de tempo e os limites de memoria e contagens desta implementacao.
