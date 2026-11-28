#!/bin/bash
#SBATCH --job-name=bfs-roadnet-validacao
#SBATCH --nodes=1
#SBATCH --ntasks=4
#SBATCH --cpus-per-task=4
#SBATCH --hint=nomultithread
#SBATCH --mem=8G
#SBATCH --time=00:20:00
#SBATCH --output=bfs-roadnet-validacao-%j.out
#SBATCH --error=bfs-roadnet-validacao-%j.err

set -euo pipefail
: "${SLURM_SUBMIT_DIR:?Execute este script com sbatch}"

if (( SLURM_NNODES != 1 || SLURM_NTASKS < 4 || SLURM_CPUS_PER_TASK < 4 )); then

    echo "a validacao exige um no, quatro tarefas e quatro CPUs por tarefa" >&2
    exit 1

fi

cd "$SLURM_SUBMIT_DIR"
module purge
module load "${MODULO_COMPILADOR:-compilers/gnu/14.2.0}"
export OMP_DYNAMIC=FALSE
export OMP_PROC_BIND=close
export OMP_PLACES=cores
export OMP_NUM_THREADS=$SLURM_CPUS_PER_TASK

GRAFO=datasets/roadNet-CA.csr.bin
PASTA="outputs/roadnet-${SLURM_JOB_ID}"
mkdir -p "$PASTA"

date -u
hostname
module list
gcc --version
mpicc --showme
mpirun --version
sha256sum src/paralelo-mpi-openmp.c datasets/preprocessador.c src/sequencial.c
gzip -t datasets/roadNet-CA.txt/roadNet-CA.txt.gz
gzip -dc datasets/roadNet-CA.txt/roadNet-CA.txt.gz > datasets/roadNet-CA.txt/roadNet-CA.txt
sha256sum datasets/roadNet-CA.txt/roadNet-CA.txt.gz datasets/roadNet-CA.txt/roadNet-CA.txt

make -B all compilar outputs/referencia-sequencial
make roadnet
sha256sum "$GRAFO"
./outputs/sequencial "$GRAFO"
./outputs/referencia-sequencial "$GRAFO" > "$PASTA/referencia-origem0.txt"

for configuracao in 1x1 1x2 2x1 2x2 2x4 4x1 4x2 4x4; do

    PROCESSOS=${configuracao%x*}
    export OMP_NUM_THREADS=${configuracao#*x}
    printf '\nconfiguracao=%s origem=0\n' "$configuracao"

    mpirun -np "$PROCESSOS" --map-by "slot:PE=$OMP_NUM_THREADS" --bind-to core \
        --mca pml ob1 --mca btl self,vader,tcp --report-bindings \
        ./outputs/mpi-openmp "$GRAFO" 0 --validar \
        --distancias "$PASTA/distancias-origem0.csv" --csv "$PASTA/metricas.csv"

    python3 tests/comparar_distancias.py "$GRAFO" "$PASTA/referencia-origem0.txt" \
        "$PASTA/distancias-origem0.csv"

done

ULTIMO=$(python3 - "$GRAFO" <<'PY'
import struct
import sys
with open(sys.argv[1], 'rb') as arquivo:
    cabecalho = struct.unpack('=8sIIqq', arquivo.read(32))
print(cabecalho[3] - 1)
PY
)

export OMP_NUM_THREADS=2

for ORIGEM in 1 "$ULTIMO"; do

    printf '\nconfiguracao=4x2 origem=%s\n' "$ORIGEM"
    mpirun -np 4 --map-by slot:PE=2 --bind-to core \
        --mca pml ob1 --mca btl self,vader,tcp \
        ./outputs/mpi-openmp "$GRAFO" "$ORIGEM" --validar --csv "$PASTA/metricas.csv"

done

printf '\nOK: 10 validacoes MPI no RoadNet-CA; oito comparacoes completas com a funcao sequencial da equipe.\n'
