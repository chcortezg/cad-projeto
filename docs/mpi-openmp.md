# BFS com MPI + OpenMP

Implementacao de Carlos Henrique Cortez Gomes em `src/paralelo-mpi-openmp.c`.
O programa usa o CSR binario produzido pelo preprocessador do projeto.
Nao altera o codigo sequencial ou as implementacoes dos outros integrantes.

## Compilar e executar no computador local

Na raiz do repositorio, com GCC, MPI e OpenMP instalados:

```bash
make all compilar
./datasets/preprocessador tests/dados/exemplo.txt outputs/exemplo.csr.bin dirigido
OMP_NUM_THREADS=2 mpirun -np 3 --bind-to none ./outputs/mpi-openmp outputs/exemplo.csr.bin 0 --validar --distancias outputs/distancias.csv --csv outputs/metricas.csv
```

Nesse exemplo, as distancias dos vertices 0 a 5 devem ser `0, 1, 1, 2, 3, -1`.
O grafo tem cinco vertices alcancados e quatro niveis, contando a origem.
`--bind-to none` facilita o teste local; a afinidade de desempenho deve seguir
a alocacao do Slurm, como no script abaixo.

Interface:

```text
mpi-openmp <grafo.csr.bin> [origem] [--validar] [--distancias arquivo.csv] [--csv metricas.csv]
```

A origem padrao e 0; uma origem fornecida deve estar em `0..n-1`.
Inalcancaveis recebem distancia -1. Sem as opcoes de saida, nenhum CSV e escrito.
`--distancias` substitui o arquivo indicado; `--csv` acrescenta uma linha de
metricas, criando o cabecalho quando necessario. Um CSV existente deve ter
o cabecalho desta versao. Nao use o mesmo CSV em jobs simultaneos.
Entrada, distancias e metricas devem usar arquivos diferentes.

## Formato e distribuicao

O cabecalho tem 32 bytes: assinatura `BFSCSR1\0`, versao `uint32_t` igual a 1,
flags `uint32_t` (0 dirigido, 1 nao dirigido), n e m `int64_t`.
Depois vem `offsets[n+1]` em `int64_t` e `vizinhos[m]` em `int32_t`.
O binario usa a representacao nativa da maquina, como o preprocessador atual;
nao e um formato portavel entre maquinas com endianness diferente.

Cada processo le diretamente sua faixa do mesmo arquivo, acessivel pelo mesmo
caminho em todos os nos. O arquivo deve permanecer inalterado durante a execucao.
Os offsets locais sao ajustados para iniciar em zero. O leitor confere tamanho,
cabecalho, limites, monotonicidade dos offsets e IDs dos vizinhos.

A particao distribui n/p vertices para cada processo e um vertice extra aos
primeiros n%p processos. Por exemplo, n=7 e p=3 produz `[0,1,2]`, `[3,4]`, `[5,6]`.
Se p>n, os processos excedentes ficam com zero vertices e continuam nas coletivas.
Cada processo guarda somente suas listas de adjacencia, suas distancias e suas
fronteiras. A particao equilibra vertices, mas nao garante equilibrio de arestas.

O preprocessador renumera os IDs presentes em ordem crescente. Portanto, a origem
e um ID do binario, que pode diferir do ID original do SNAP. O preprocessador atual
nao exporta o mapeamento. Vertices isolados ausentes da lista de arestas nao sao
inferidos de comentarios. O exemplo usa um laco, removido no preprocessamento,
para manter o vertice 5. Os testes tambem criam CSR diretamente para cobrir
vertices isolados e grafos inteiramente sem arestas.

## Um nivel da BFS

1. As threads percorrem a fronteira local com `schedule(dynamic, 64)`.
2. Cada thread acrescenta candidatos ao seu proprio buffer; nao modifica distancias.
3. A thread principal agrupa candidatos por dono do vertice.
4. `MPI_Alltoall` troca as contagens e `MPI_Alltoallv` troca os IDs.
5. O dono aceita cada vertice ainda nao visitado, grava nivel+1 e cria a nova fronteira.
6. `MPI_Allreduce` soma os tamanhos das novas fronteiras. Zero encerra todos os processos.

Por exemplo, dois vertices da fronteira podem descobrir o mesmo vizinho 3.
Mesmo que cheguem duas copias de 3, seu dono aceita somente a primeira.
A marcacao acontece sequencialmente depois da regiao OpenMP, evitando corridas.
O processo nao mantem uma copia das distancias remotas; candidatos remotos ja
visitados podem voltar a ser enviados e ser descartados pelo dono.

Todas as chamadas MPI ocorrem na thread que inicializou MPI. O programa solicita
`MPI_THREAD_FUNNELED` e verifica o suporte recebido. Erros nos buffers das threads
sao sinalizados e tratados pela thread principal depois da regiao paralela.

Essa versao prioriza uma implementacao simples e verificavel. A montagem dos
buffers e a aceitacao das descobertas sao sequenciais dentro de cada processo.
Grafos com hubs, muitos candidatos repetidos ou grande diametro podem ter ganho
limitado. Os buffers podem ocupar memoria proporcional as arestas examinadas no
nivel; ha copias adicionais para envio e recebimento. Cada envio/recebimento por
processo em um nivel deve caber em `INT_MAX`, limite da interface MPI_Alltoallv
utilizada. A versao detecta o excesso e encerra; nao implementa troca em lotes.
O formato limita n a `INT32_MAX` vertices e suporta offsets de 64 bits.

## Validacao

```bash
make test-mpi-openmp
make test-mpi-openmp-stress
```

A bateria padrao varia processos em 1, 2, 3 e 5 e threads em 1, 2 e 4.
Ela verifica todas as distancias contra uma BFS independente em Python e,
quando a origem e 0, contra a funcao de `src/sequencial.c`, sem modificar esse
arquivo. O auxiliar `tests/referencia_sequencial.c` apenas expoe as distancias
calculadas pela funcao existente. A origem da implementacao do colega continua 0.

Ha caminhos, estrelas, ciclos, lacos, duplicatas, componentes desconectados,
vertices isolados, origem diferente de zero, p>n, n nao divisivel por p,
fronteiras largas e grafos aleatorios com semente fixa. Os testes verificam
tambem os CSVs, o pipeline com o preprocessador, entradas malformadas,
argumentos invalidos, falhas de escrita e a protecao dos arquivos de entrada.
Uma falha deve retornar codigo diferente de zero, sem deixar os demais processos
presos em coletivas. Cada execucao de teste tem tempo limite.

A bateria adicional `test-mpi-openmp-stress` confere um grafo dirigido de 50.000
vertices com aproximadamente 450.000 arcos e um caminho com 4.097 niveis. Usa
1 processo/1 thread, 2 processos/4 threads e 5 processos/2 threads. Esses casos
exercitam buffers maiores e muitas trocas de fronteira; nao substituem a analise
de desempenho nos datasets da equipe.

`--validar` e uma verificacao adicional no proprio executavel: reune as distancias
em P0, le o grafo completo nesse processo e compara cada distancia com uma BFS
sequencial por fila. A leitura extra, a coleta e essa BFS ficam fora do tempo
paralelo. Essa opcao exige memoria para o grafo inteiro em P0; valide antes das
medicoes grandes. Use `--distancias` para verificacao externa.

Para reduzir a matriz durante diagnosticos, use, por exemplo:

```bash
BFS_TEST_CONFIGS=1x1,2x4,5x2 make test-mpi-openmp
```

Outras variaveis dos testes: `MPIEXEC`, `MPIEXEC_FLAGS`, `BFS_PROGRAM` e
`BFS_TEST_TIMEOUT`. As opcoes padrao do lancador sao especificas do Open MPI e
permitem sobrealocacao somente nos testes pequenos. Mesmo com uma matriz reduzida,
os testes de erro e de pipeline podem usar ate cinco processos e quatro threads.

## Tempos e metricas

Todos os tempos sao expressos em segundos. O CSV registra grafo, direcao, n, m,
origem, alcancados, niveis, processos e threads por processo.

- `tempo_carga_s`: maximo dos tempos de leitura e validacao do CSR entre processos.
- `tempo_bfs_s`: maximo dos tempos da BFS entre processos, apos barreira inicial.
  Inclui expansao, montagem/alocacao dos buffers de candidatos, comunicacao,
  aceitacao de descobertas e deteccao de termino. Exclui leitura, alocacao inicial
  de fronteiras/contagens, inicializacao das distancias, coleta final, validacao e CSV.
- `tempo_coletivas_s`: maximo, entre processos, da soma dos tempos gastos dentro
  de Alltoall, Alltoallv e Allreduce do laco. Inclui espera por outros processos.
  Esse valor ja faz parte do tempo BFS; nao deve ser somado a ele nem interpretado
  como custo puro da rede. O processo com o maior valor pode diferir daquele
  que teve o maior tempo BFS.

Niveis inclui a origem: uma BFS que visita somente a origem tem um nivel.
O tempo sequencial atual tambem exclui leitura e inicializacao das distancias.
Use a mesma otimizacao do compilador, o mesmo grafo, direcao e origem nas comparacoes.
Execute a validacao separadamente, defina aquecimentos e repeticoes e apresente a
mediana e a dispersao, sem usar grafos pequenos como prova de desempenho.

Speedup = tempo sequencial / tempo paralelo. Para esta CPU hibrida, declare
eficiencia = speedup / (processos * threads por processo). Escalabilidade forte
mantem o grafo fixo. Escalabilidade fraca exige uma familia de grafos cujo trabalho
por recurso seja comparavel; apenas trocar RoadNet por LiveJournal nao estabelece
essa equivalencia. A escolha da familia e a coleta consolidada devem ser alinhadas
com Guilherme e a equipe.

## Executar no NPAD

Em 28/11/2026, a verificacao por SSH encontrou `amd-512` ativa, modulo
`compilers/gnu/14.2.0` disponivel e Open MPI 4.1.6 em `/usr/bin`.
Confira novamente ao executar; compilar e rodar deve usar o mesmo ambiente MPI.

Para executar as baterias de correcao e de esforco em um no de calculo,
no NPAD, dentro da copia do repositorio:

```bash
sbatch -p amd-512 scripts/validar-mpi-openmp.slurm
```

Esse script recompila os fontes e executa os mesmos testes locais. Reserva um
no, cinco processos, quatro CPUs por processo e 2 GB por ate dez minutos.
As combinacoes testadas cabem nessa alocacao. O lancador fica sem binding
nessa bateria de correcao; o script de medicoes abaixo configura afinidade.
Os logs ficam em `outputs/testes-npad-ID_DO_JOB.log` e
`outputs/stress-npad-ID_DO_JOB.log`, alem da saida e do erro do Slurm.
Ao terminar, ele tambem gera o CSR do exemplo pequeno no diretorio compartilhado.

Para validar sua versao no RoadNet-CA real, usando o preprocessador e a funcao
sequencial existentes da equipe, primeiro obtenha o arquivo publico do SNAP.
No NPAD, na raiz do repositorio:

```bash
mkdir -p datasets/roadNet-CA.txt
curl --fail --location --retry 3 --output datasets/roadNet-CA.txt/roadNet-CA.txt.gz https://snap.stanford.edu/data/roadNet-CA.txt.gz
sbatch -p amd-512 scripts/validar-roadnet-mpi-openmp.slurm
```

Esse script reserva um no, ate 16 cores e 8 GB por ate 20 minutos. Dentro do job,
confere o gzip, descomprime a entrada, gera o CSR nao dirigido e executa a funcao
sequencial da equipe para obter o vetor de referencia com origem 0.
Depois executa, uma configuracao por vez, `1x1`, `1x2`, `2x1`, `2x2`, `2x4`,
`4x1`, `4x2` e `4x4` (processos x threads por processo), comparando todas as
distancias com essa referencia. Tambem confere as origens 1 e n-1 com `--validar`.

`tests/comparar_distancias.py` compara os arquivos por leitura sequencial, sem
carregar dois vetores completos em Python. O CSV de distancias e reutilizado
entre configuracoes, e cada comparacao aprovada e registrada no log.
O vetor de referencia, as distancias da ultima configuracao com origem 0 e as
metricas ficam em `outputs/roadnet-ID_DO_JOB/`.

Essa bateria usa explicitamente os componentes Open MPI 4.1 `ob1/self,vader,tcp`
como configuracao conhecida para correcao. Em um no, as trocas entre processos
podem usar memoria compartilhada; o teste nao comprova uso de InfiniBand.
Os tempos sao registros de execucao, sem aquecimento ou repeticoes para analise
estatistica. A bateria nao substitui os experimentos de desempenho da equipe.

No NPAD, dentro da copia do repositorio:

```bash
module load compilers/gnu/14.2.0
make all compilar
./datasets/preprocessador tests/dados/exemplo.txt outputs/exemplo.csr.bin dirigido
sbatch -p amd-512 scripts/mpi-openmp.slurm outputs/exemplo.csr.bin 0
```

O script solicita inicialmente um no, dois processos e duas CPUs por processo.
Carrega o modulo GNU, recompila a versao hibrida, registra ambiente e afinidade,
valida uma vez, faz um aquecimento e grava cinco repeticoes em um CSV por job.
Cada repeticao inicia um novo mpirun; a criacao de processos e a carga do grafo
ficam fora do tempo BFS, e o cache de arquivos pode estar aquecido.
Nao execute benchmarks no no de login.

Para variar processos e threads, no NPAD:

```bash
sbatch -p amd-512 --ntasks=4 --cpus-per-task=4 scripts/mpi-openmp.slurm datasets/roadNet-CA.csr.bin 0
REPS=10 AQUECIMENTOS=2 VALIDAR=0 sbatch -p amd-512 --ntasks=8 --cpus-per-task=2 scripts/mpi-openmp.slurm datasets/roadNet-CA.csr.bin 0
```

Esses exemplos dependem da existencia dos datasets nesse caminho. `VALIDAR=0`
pressupoe uma validacao anterior da entrada/configuracao. Para varios nos, use
`--nodes` e uma distribuicao explicita por no, por exemplo `--nodes=2
--ntasks=4 --ntasks-per-node=2 --cpus-per-task=2`.
O grafo e os executaveis precisam estar no sistema de arquivos compartilhado.

O mapeamento padrao e `--map-by slot:PE=<threads> --bind-to core`, com
`OMP_PLACES=cores` e `OMP_PROC_BIND=close`. O script solicita tambem
`--hint=nomultithread`, para reservar um hardware thread por core. Isso importa
na amd-512: os nos consultados tem dois hardware threads por core, enquanto PE
nesse mapeamento conta cores. No teste sem esse hint, o MPI recusou o binding;
com ele, o teste passou e os bindings mostraram cores separados entre ranks.
Confira os bindings registrados.
Se o ambiente exigir outro mapeamento, `MPIEXEC_FLAGS` substitui as opcoes do
lancador por uma lista de palavras separadas por espacos, sem avaliacao de shell.
Registre e justifique qualquer mudanca; `--bind-to none` nao e uma recomendacao
universal para os experimentos. `MODULO_COMPILADOR` permite mudar o modulo.

No teste de 28/11/2026, a configuracao automatica do MPI completou a BFS entre
dois nos, mas registrou avisos ao inicializar OpenFabrics/InfiniBand. Uma consulta
de `ompi_info` no no de login tambem indicou erro de simbolo ao carregar UCX.
Essas evidencias nao comprovam uso de InfiniBand. Confirme o ambiente apropriado
com o suporte do NPAD antes de coletar resultados de escalabilidade entre nos.

Para uma verificacao de correcao com transporte explicitamente TCP entre nos,
mantendo memoria compartilhada no mesmo no, o Open MPI 4.1 permite selecionar
`ob1` e os componentes `self,vader,tcp`. Esse modo e um diagnostico separado;
nao e imposto pelo script nem substitui a configuracao de rede dos experimentos.
No NPAD, com o CSR do exemplo ja criado:

```bash
MPIEXEC_FLAGS='--map-by slot:PE=2 --bind-to core --mca pml ob1 --mca btl self,vader,tcp' REPS=1 AQUECIMENTOS=0 VALIDAR=1 sbatch -p amd-512 --nodes=2 --ntasks=4 --ntasks-per-node=2 --cpus-per-task=2 --mem=1G --time=00:03:00 scripts/mpi-openmp.slurm outputs/exemplo.csr.bin 0
```

Aceitacao de `sbatch` nao comprova sucesso. Confira o ID retornado:

```bash
squeue -j ID_DO_JOB
sacct -j ID_DO_JOB --format=JobID,JobName,State,ExitCode,Elapsed,AllocCPUS
cat bfs-mpi-openmp-ID_DO_JOB.out
cat bfs-mpi-openmp-ID_DO_JOB.err
cat outputs/mpi-openmp-ID_DO_JOB.csv
```

## Referencias

- [MPI_Alltoallv, Open MPI 4.1](https://www.open-mpi.org/doc/v4.1/man3/MPI_Alltoallv.3.php)
- [MPI_Allreduce, Open MPI 4.1](https://www.open-mpi.org/doc/v4.1/man3/MPI_Allreduce.3.php)
- [MPI_Init_thread, Open MPI 4.1](https://www.open-mpi.org/doc/v4.1/man3/MPI_Init_thread.3.php)
- [Open MPI 5.0: execucao com Slurm](https://docs.open-mpi.org/en/v5.0.x/launching-apps/slurm.html)
- [Open MPI 4: comunicacao TCP](https://www.open-mpi.org/faq/?category=tcp)
- [Open MPI 4: InfiniBand e UCX](https://www.open-mpi.org/faq/?category=openfabrics)
- [Dataset oficial RoadNet-CA, SNAP](https://snap.stanford.edu/data/roadNet-CA.html)
