#!/bin/bash
#SBATCH --job-name=bfs-cuda
#SBATCH --partition=gpu-4-a100   # troque por gpu-8-v100, gpu-8-h100 ou gpu-4-h200
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=8
#SBATCH --gres=gpu:1
#SBATCH --time=00:30:00
#SBATCH --output=bfs_cuda_%j.out
#SBATCH --error=bfs_cuda_%j.err
# Uso (a partir da raiz do repositorio): sbatch src/cuda/script.sh
# Ou escolhendo a particao: sbatch -p gpu-8-v100 src/cuda/script.sh

set -euo pipefail

GRAFOS=${GRAFOS:-"datasets/roadNet-CA.csr.bin datasets/soc-LiveJournal1.csr.bin datasets/soc-LiveJournal1-dirigido.csr.bin datasets/com-orkut.ungraph.csr.bin"}
ORIGEM=${ORIGEM:-0}
REPS=${REPS:-10}
CSV=${CSV:-outputs/resultados_cuda.csv}
VALIDAR=${VALIDAR:-1}
JOB_ID=${SLURM_JOB_ID:-local}

module load compilers/nvidia/cuda/12.6

echo "Particao: ${SLURM_JOB_PARTITION:-local} | No: ${SLURMD_NODENAME:-$(hostname)} | Job: $JOB_ID"
nvidia-smi --query-gpu=name,memory.total --format=csv,noheader

mkdir -p outputs "$(dirname "$CSV")"

BIN_SIMPLES="outputs/bfs_cuda_${JOB_ID}"
BIN_FRONTEIRA="outputs/bfs_frontier_cuda_${JOB_ID}"
trap 'rm -f "$BIN_SIMPLES" "$BIN_FRONTEIRA"' EXIT

# Um binario so, com codigo para V100 (sm_70), A100 (sm_80) e H100/H200 (sm_90)
ARCH="-gencode arch=compute_70,code=sm_70 -gencode arch=compute_80,code=sm_80 -gencode arch=compute_90,code=sm_90"
nvcc -O3 $ARCH src/cuda/bfs.cu -o "$BIN_SIMPLES"
nvcc -O3 $ARCH src/cuda/bfs_frontier.cu -o "$BIN_FRONTEIRA"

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

EXTRA_ARGS=()
if [[ "$VALIDAR" == "1" ]]; then
    EXTRA_ARGS+=(--validar)
fi

for grafo in "${GRAFOS_VALIDOS[@]}"; do
    echo "=== Grafo: $grafo ==="
    echo "--- Versao simples ---"
    "./$BIN_SIMPLES" "$grafo" "$ORIGEM" "$REPS" "$CSV" "${EXTRA_ARGS[@]}"
    echo "--- Versao com fronteira ---"
    "./$BIN_FRONTEIRA" "$grafo" "$ORIGEM" "$REPS" "$CSV" "${EXTRA_ARGS[@]}"
done
