#!/bin/bash
#SBATCH --job-name=bfs-validacao
#SBATCH --nodes=1
#SBATCH --ntasks=5
#SBATCH --cpus-per-task=4
#SBATCH --mem=2G
#SBATCH --time=00:10:00
#SBATCH --output=bfs-validacao-%j.out
#SBATCH --error=bfs-validacao-%j.err

set -euo pipefail
: "${SLURM_SUBMIT_DIR:?Execute este script com sbatch}"

if (( SLURM_NNODES != 1 || SLURM_NTASKS < 5 || SLURM_CPUS_PER_TASK < 4 )); then

    echo "a bateria exige um no, pelo menos cinco processos e quatro CPUs por processo" >&2
    exit 1

fi

cd "$SLURM_SUBMIT_DIR"
module purge
module load "${MODULO_COMPILADOR:-compilers/gnu/14.2.0}"
export OMP_PROC_BIND=false
export OMP_DYNAMIC=FALSE
export OMP_NUM_THREADS=$SLURM_CPUS_PER_TASK

date -u
hostname
module list
gcc --version
mpicc --showme
mpirun --version
python3 --version
sha256sum src/paralelo-mpi-openmp.c

make -B all compilar outputs/referencia-sequencial
make test-mpi-openmp | tee "outputs/testes-npad-${SLURM_JOB_ID}.log"
make test-mpi-openmp-stress | tee "outputs/stress-npad-${SLURM_JOB_ID}.log"
./datasets/preprocessador tests/dados/exemplo.txt outputs/exemplo.csr.bin dirigido
