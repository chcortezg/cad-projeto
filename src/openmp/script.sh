#!/bin/bash
#SBATCH --job-name=bfs-omp-gpu
#SBATCH --partition=gpu-4-a100   # troque por gpu-8-v100, gpu-8-h100 ou gpu-4-h200
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=8
#SBATCH --gres=gpu:1
#SBATCH --time=00:30:00
#SBATCH --output=bfs_omp_gpu_%j.out
#SBATCH --error=bfs_omp_gpu_%j.err
# Uso (a partir da raiz do repositorio): sbatch src/openmp/script.sh
# Ou especificando compilador/flags no NPAD (conferir modulos com `module avail`):
#   OPENMP_OFFLOAD_CC=nvc OPENMP_OFFLOAD_FLAGS="-O3 -mp=gpu" sbatch -p gpu-4-a100 src/openmp/script.sh

set -euo pipefail

GRAFOS=${GRAFOS:-"datasets/roadNet-CA.csr.bin datasets/soc-LiveJournal1.csr.bin datasets/soc-LiveJournal1-dirigido.csr.bin datasets/com-orkut.ungraph.csr.bin"}
ORIGEM=${ORIGEM:-0}
REPS=${REPS:-10}
CSV=${CSV:-outputs/resultados_openmp_gpu.csv}
VALIDAR=${VALIDAR:-1}
JOB_ID=${SLURM_JOB_ID:-local}

OPENMP_OFFLOAD_CC=${OPENMP_OFFLOAD_CC:-nvc}
OPENMP_OFFLOAD_FLAGS=${OPENMP_OFFLOAD_FLAGS:-""}
if [[ -z "$OPENMP_OFFLOAD_FLAGS" ]]; then
    if [[ "$(basename "$OPENMP_OFFLOAD_CC")" == nvc* ]]; then
        OPENMP_OFFLOAD_FLAGS="-O3 -mp=gpu -Minfo=mp"
    else
        OPENMP_OFFLOAD_FLAGS="-O3 -std=c11 -Wall -Wextra -Wpedantic -fopenmp"
    fi
fi

if ! command -v "$OPENMP_OFFLOAD_CC" >/dev/null 2>&1; then
    if [[ "$(basename "$OPENMP_OFFLOAD_CC")" == nvc* ]] && type module >/dev/null 2>&1; then
        module load compilers/nvidia/nvhpc/24.11 || true
    fi
fi

if ! command -v "$OPENMP_OFFLOAD_CC" >/dev/null 2>&1; then
    echo "Erro: compilador '$OPENMP_OFFLOAD_CC' nao encontrado no PATH." >&2
    echo "Carregue um modulo com suporte a OpenMP GPU offload (ex.: NVHPC 'nvc', Clang ou GCC offload) com 'module avail' e informe OPENMP_OFFLOAD_CC/OPENMP_OFFLOAD_FLAGS." >&2
    exit 1
fi

echo "Particao: ${SLURM_JOB_PARTITION:-local} | No: ${SLURMD_NODENAME:-$(hostname)} | Job: $JOB_ID"
echo "Compilador: $OPENMP_OFFLOAD_CC $OPENMP_OFFLOAD_FLAGS"
nvidia-smi --query-gpu=name,memory.total --format=csv,noheader

mkdir -p outputs "$(dirname "$CSV")"

BIN_OMP="outputs/bfs_omp_gpu_${JOB_ID}"
trap 'rm -f "$BIN_OMP"' EXIT

# shellcheck disable=SC2086
"$OPENMP_OFFLOAD_CC" $OPENMP_OFFLOAD_FLAGS src/openmp/bfs_openmp_gpu.c -o "$BIN_OMP"

GRAFOS_VALIDOS=()
for g in $GRAFOS; do
    if [[ -f "$g" ]]; then
        GRAFOS_VALIDOS+=("$g")
    else
        echo "Aviso: dataset nao encontrado e ignorado: $g" >&2
    fi
done

if (( ${#GRAFOS_VALIDOS[@]} == 0 )); then
    echo "Erro: nenhum dos datasets informados em GRAFOS foi encontrado." >&2
    exit 1
fi

EXTRA_FLAGS=(--reps "$REPS" --csv "$CSV" --exigir-gpu)
if [[ "$VALIDAR" == "1" ]]; then
    EXTRA_FLAGS+=(--validar)
fi

for grafo in "${GRAFOS_VALIDOS[@]}"; do
    echo "=== Grafo: $grafo ==="
    "./$BIN_OMP" "$grafo" "$ORIGEM" "${EXTRA_FLAGS[@]}"
done
