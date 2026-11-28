#!/bin/bash
#SBATCH --job-name=bfs-mpi-openmp
#SBATCH --nodes=1
#SBATCH --ntasks=2
#SBATCH --cpus-per-task=2
#SBATCH --hint=nomultithread
#SBATCH --time=00:10:00
#SBATCH --output=bfs-mpi-openmp-%j.out
#SBATCH --error=bfs-mpi-openmp-%j.err

set -euo pipefail

if (( $# < 1 || $# > 2 )); then

    echo "uso: sbatch -p <particao> scripts/mpi-openmp.slurm <grafo.csr.bin> [origem]" >&2
    exit 1

fi

: "${SLURM_SUBMIT_DIR:?Execute este script com sbatch}"
: "${SLURM_NTASKS:?Numero de processos nao definido}"
: "${SLURM_CPUS_PER_TASK:?Numero de threads nao definido}"

cd "$SLURM_SUBMIT_DIR"
GRAFO=$1
ORIGEM=${2:-0}
REPS=${REPS:-5}
AQUECIMENTOS=${AQUECIMENTOS:-1}
VALIDAR=${VALIDAR:-1}

if [[ ! "$REPS" =~ ^[1-9][0-9]*$ || ! "$AQUECIMENTOS" =~ ^(0|[1-9][0-9]*)$ ||
      ! "$VALIDAR" =~ ^[01]$ ]]; then

    echo "REPS deve ser positivo; AQUECIMENTOS nao negativo; VALIDAR deve ser 0 ou 1" >&2
    exit 1

fi

module purge
module load "${MODULO_COMPILADOR:-compilers/gnu/14.2.0}"
export OMP_NUM_THREADS=$SLURM_CPUS_PER_TASK
export OMP_DYNAMIC=FALSE
export OMP_PROC_BIND=close
export OMP_PLACES=cores

flags=(--map-by "slot:PE=$OMP_NUM_THREADS" --bind-to core)

if [[ -v MPIEXEC_FLAGS ]]; then

    read -r -a flags <<< "$MPIEXEC_FLAGS"

fi

date -u
hostname
module list
mpicc --showme
mpirun --version
sha256sum src/paralelo-mpi-openmp.c
ls -l "$GRAFO"
printf 'job=%s nos=%s processos=%s threads/processo=%s afinidade=%s lugares=%s\n' \
    "$SLURM_JOB_ID" "$SLURM_JOB_NODELIST" "$SLURM_NTASKS" "$OMP_NUM_THREADS" "$OMP_PROC_BIND" "$OMP_PLACES"
printf 'opcoes mpirun:'
printf ' %q' "${flags[@]}"
printf '\n'

make -B mpi-openmp

if (( VALIDAR )); then

    mpirun -np "$SLURM_NTASKS" "${flags[@]}" --report-bindings \
        ./outputs/mpi-openmp "$GRAFO" "$ORIGEM" --validar

fi

for (( i = 0; i < AQUECIMENTOS; i++ )); do

    mpirun -np "$SLURM_NTASKS" "${flags[@]}" ./outputs/mpi-openmp "$GRAFO" "$ORIGEM"

done

for (( i = 0; i < REPS; i++ )); do

    mpirun -np "$SLURM_NTASKS" "${flags[@]}" ./outputs/mpi-openmp "$GRAFO" "$ORIGEM" \
        --csv "outputs/mpi-openmp-${SLURM_JOB_ID}.csv"

done
