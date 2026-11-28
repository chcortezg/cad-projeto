#!/bin/bash
#SBATCH --job-name=bfs-omp-bateria
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --exclusive
#SBATCH --hint=nomultithread
#SBATCH --time=02:00:00
#SBATCH --output=bfs_omp_%j.out
#SBATCH --error=bfs_omp_%j.err
#
# Bateria de testes OpenMP (OMP_PROC_BIND / OMP_PLACES / OMP_NUM_THREADS) no NPAD.
# Se a particao nao permitir --exclusive, substitua pela diretiva abaixo:
#   #SBATCH --cpus-per-task=32
#
# Exemplos de submissao (informe a particao de CPU com -p):
#   1) Coletar apenas topologia do no (funciona antes mesmo do codigo OpenMP existir):
#      MODO=topologia sbatch -p <particao> src/openmp/bateria_openmp.sh
#
#   2) Rodada piloto (1 repeticao, sem warmup, verifica afinidade real das threads):
#      MODO=piloto BIN=./outputs/bfs_openmp sbatch -p <particao> src/openmp/bateria_openmp.sh
#
#   3) Bateria completa de benchmarks:
#      BIN=./outputs/bfs_openmp REPS=5 sbatch -p <particao> src/openmp/bateria_openmp.sh
#
# Variaveis opcionais:
#   SRC, BIN, CC, CFLAGS, GRAFOS, BIND_POLICIES, PLACES, WAIT_POLICY,
#   THREADS_LIST, WARMUP, REPS, EXTRA_ARGS, LOG_AFINIDADE, OUT_DIR

set -euo pipefail

MODO=${MODO:-bateria}
SRC=${SRC:-src/openmp/bfs_openmp.c}
BIN=${BIN:-./outputs/bfs_openmp}
CC=${CC:-gcc}
CFLAGS=${CFLAGS:--O3 -std=c11 -fopenmp}
GRAFOS=${GRAFOS:-"datasets/roadNet-CA.csr.bin datasets/soc-LiveJournal1.csr.bin datasets/soc-LiveJournal1-dirigido.csr.bin datasets/com-orkut.ungraph.csr.bin"}
BIND_POLICIES=${BIND_POLICIES:-"false close spread"}
PLACES=${PLACES:-cores}
WAIT_POLICY=${WAIT_POLICY:-ACTIVE}
THREADS_LIST=${THREADS_LIST:-""}
EXTRA_ARGS=${EXTRA_ARGS:-""}
LOG_AFINIDADE=${LOG_AFINIDADE:-0}

JOB_ID=${SLURM_JOB_ID:-local}
PARTICAO=${SLURM_JOB_PARTITION:-local}
NO_EXEC=${SLURMD_NODENAME:-$(hostname 2>/dev/null || echo desconhecido)}
OUT_DIR=${OUT_DIR:-"outputs/bateria_omp_${JOB_ID}"}

case "$MODO" in
    topologia)
        WARMUP=${WARMUP:-0}
        REPS=${REPS:-0}
        ;;
    piloto)
        WARMUP=${WARMUP:-0}
        REPS=${REPS:-1}
        ;;
    bateria)
        WARMUP=${WARMUP:-1}
        REPS=${REPS:-5}
        ;;
    *)
        echo "Erro: MODO invalido '$MODO'. Use: topologia, piloto ou bateria." >&2
        exit 1
        ;;
esac

mkdir -p "$OUT_DIR"

coletar_topologia() {
    local topo_file="$OUT_DIR/topologia.txt"
    {
        echo "=== Coleta de Topologia NPAD ==="
        echo "Data/Hora          : $(date -Iseconds 2>/dev/null || date)"
        echo "Hostname           : $(hostname 2>/dev/null || echo N/A)"
        echo "SLURM_JOB_ID       : ${SLURM_JOB_ID:-N/A}"
        echo "SLURM_JOB_PARTITION: ${SLURM_JOB_PARTITION:-N/A}"
        echo "SLURM_CPUS_ON_NODE : ${SLURM_CPUS_ON_NODE:-N/A}"
        echo "SLURM_CPUS_PER_TASK: ${SLURM_CPUS_PER_TASK:-N/A}"
        echo "MODO               : $MODO"
        echo ""
        echo "--- Compilador ($CC) ---"
        if command -v "$CC" >/dev/null 2>&1; then
            "$CC" --version | head -n 1
        else
            echo "$CC nao encontrado no PATH"
        fi
        echo ""
        echo "--- lscpu ---"
        if command -v lscpu >/dev/null 2>&1; then
            lscpu
        else
            echo "lscpu indisponivel"
        fi
        echo ""
        echo "--- numactl --hardware ---"
        if command -v numactl >/dev/null 2>&1; then
            numactl --hardware
        else
            echo "numactl indisponivel"
        fi
        echo ""
        echo "--- /proc/self/status (Cpus_allowed / Mems_allowed) ---"
        if [[ -r /proc/self/status ]]; then
            grep -E 'Cpus_allowed|Mems_allowed' /proc/self/status || true
        else
            echo "/proc/self/status indisponivel"
        fi
    } > "$topo_file"

    echo "Topologia salva em: $topo_file"
    echo "Particao: $PARTICAO | No: $NO_EXEC | Job: $JOB_ID | Modo: $MODO"
    if command -v lscpu >/dev/null 2>&1; then
        lscpu | grep -E 'Model name|Socket\(s\)|Core\(s\) per socket|Thread\(s\) per core|NUMA node\(s\)|CPU\(s\):' || true
    fi
}

detectar_threads() {
    local max_cores=""

    if command -v lscpu >/dev/null 2>&1; then
        max_cores=$(lscpu -p=CORE,SOCKET 2>/dev/null | grep -v '^#' | sort -u | wc -l | tr -d ' ')
    fi

    if [[ -z "$max_cores" || ! "$max_cores" =~ ^[0-9]+$ || "$max_cores" -le 0 ]]; then
        if [[ -n "${SLURM_CPUS_ON_NODE:-}" && "${SLURM_CPUS_ON_NODE}" =~ ^[0-9]+$ ]]; then
            max_cores="$SLURM_CPUS_ON_NODE"
        elif command -v nproc >/dev/null 2>&1; then
            max_cores=$(nproc)
        else
            max_cores=1
        fi
    fi

    if [[ -n "${SLURM_CPUS_PER_TASK:-}" && "${SLURM_CPUS_PER_TASK}" =~ ^[0-9]+$ ]]; then
        if (( SLURM_CPUS_PER_TASK < max_cores )); then
            max_cores="$SLURM_CPUS_PER_TASK"
        fi
    fi

    local lista=()
    local t=1
    while (( t <= max_cores )); do
        lista+=("$t")
        t=$(( t * 2 ))
    done

    local ultimo="${lista[$((${#lista[@]} - 1))]}"
    if (( ultimo != max_cores )); then
        lista+=("$max_cores")
    fi

    echo "${lista[*]}"
}

csv_escape() {
    local s="$1"
    s=${s//$'\r'/}
    s=${s//$'\n'/ | }
    s=${s//\"/\"\"}
    printf '"%s"' "$s"
}

executar_uma_vez() {
    local bin="$1"
    local grafo="$2"
    local extra="$3"
    local tmp_out
    tmp_out=$(mktemp)

    local t0 t1 rc
    t0=$(date +%s.%N)
    set +e
    if [[ -n "$extra" ]]; then
        # shellcheck disable=SC2086
        "$bin" "$grafo" $extra >"$tmp_out" 2>&1
    else
        "$bin" "$grafo" >"$tmp_out" 2>&1
    fi
    rc=$?
    set -e
    t1=$(date +%s.%N)

    local wall
    wall=$(awk -v a="$t0" -v b="$t1" 'BEGIN { printf "%.6f", (b - a) }')

    EXEC_RC="$rc"
    EXEC_WALL="$wall"
    EXEC_OUT=$(cat "$tmp_out")
    rm -f "$tmp_out"
}

coletar_topologia

if [[ "$MODO" == "topologia" ]]; then
    echo "Modo topologia concluido."
    exit 0
fi

# Preparacao e validacao do binario OpenMP
if [[ ! -x "$BIN" ]]; then
    if [[ -f "$SRC" ]]; then
        echo "Compilando $SRC -> $BIN ..."
        mkdir -p "$(dirname "$BIN")"
        # shellcheck disable=SC2086
        "$CC" $CFLAGS "$SRC" -o "$BIN"
    else
        echo "Erro: executavel '$BIN' nao encontrado e fonte '$SRC' inexistente." >&2
        echo "Adicione o codigo BFS OpenMP ou informe BIN=/caminho/binario ou SRC=/caminho/fonte.c." >&2
        exit 1
    fi
fi

# Validacao dos datasets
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

if [[ -z "$THREADS_LIST" ]]; then
    THREADS_LIST=$(detectar_threads)
fi

CSV_FILE="$OUT_DIR/bateria_resumo.csv"
LOG_FILE="$OUT_DIR/execucoes.log"
AFF_FILE="$OUT_DIR/afinidade.log"

printf "job_id,particao,no,modo,grafo,omp_proc_bind,omp_places,omp_num_threads,omp_wait_policy,rep,exit_code,tempo_wall_s,saida_resumo\n" > "$CSV_FILE"
: > "$LOG_FILE"
if [[ "$MODO" == "piloto" || "$LOG_AFINIDADE" == "1" ]]; then
    : > "$AFF_FILE"
fi

export OMP_DYNAMIC=FALSE
export OMP_WAIT_POLICY="$WAIT_POLICY"
export OMP_AFFINITY_FORMAT="thread=%n host=%H affinity=%A"

echo "=== Iniciando bateria OpenMP ==="
echo "Binario       : $BIN"
echo "Politicas     : $BIND_POLICIES"
echo "OMP_PLACES    : $PLACES (unset quando bind=false)"
echo "OMP_WAIT      : $WAIT_POLICY"
echo "Threads       : $THREADS_LIST"
echo "Warmup / Reps : $WARMUP / $REPS"
echo "Grafos        : ${GRAFOS_VALIDOS[*]}"

primeiro_combo=1

for grafo in "${GRAFOS_VALIDOS[@]}"; do
    for bind in $BIND_POLICIES; do
        for threads in $THREADS_LIST; do
            export OMP_NUM_THREADS="$threads"
            export OMP_PROC_BIND="$bind"

            if [[ "$bind" == "false" ]]; then
                unset OMP_PLACES
                places_usado="unset"
            else
                export OMP_PLACES="$PLACES"
                places_usado="$PLACES"
            fi

            if [[ "$MODO" == "piloto" ]]; then
                export OMP_DISPLAY_AFFINITY=TRUE
                export OMP_DISPLAY_ENV=TRUE
            else
                export OMP_DISPLAY_AFFINITY=FALSE
                export OMP_DISPLAY_ENV=FALSE
            fi

            # Warmup (fora das medicoes)
            for (( w=1; w<=WARMUP; w++ )); do
                if [[ "$MODO" == "bateria" && "$LOG_AFINIDADE" == "1" && "$primeiro_combo" -eq 1 && "$w" -eq 1 ]]; then
                    export OMP_DISPLAY_AFFINITY=TRUE
                    export OMP_DISPLAY_ENV=TRUE
                fi

                executar_uma_vez "$BIN" "$grafo" "$EXTRA_ARGS"

                if [[ "$MODO" == "bateria" && "$LOG_AFINIDADE" == "1" && "$primeiro_combo" -eq 1 && "$w" -eq 1 ]]; then
                    {
                        echo "=== Afinidade (warmup) | grafo=$grafo bind=$bind places=$places_usado threads=$threads ==="
                        printf "%s\n\n" "$EXEC_OUT"
                    } >> "$AFF_FILE"
                    export OMP_DISPLAY_AFFINITY=FALSE
                    export OMP_DISPLAY_ENV=FALSE
                fi

                if (( EXEC_RC != 0 )); then
                    echo "Aviso: warmup $w falhou (rc=$EXEC_RC) para grafo=$grafo bind=$bind threads=$threads" >&2
                fi
            done

            # Execucoes medidas
            for (( r=1; r<=REPS; r++ )); do
                if [[ "$MODO" == "bateria" && "$LOG_AFINIDADE" == "1" && "$primeiro_combo" -eq 1 && "$WARMUP" -eq 0 && "$r" -eq 1 ]]; then
                    export OMP_DISPLAY_AFFINITY=TRUE
                    export OMP_DISPLAY_ENV=TRUE
                fi

                executar_uma_vez "$BIN" "$grafo" "$EXTRA_ARGS"

                if [[ "$MODO" == "piloto" ]]; then
                    {
                        echo "=== Piloto | grafo=$grafo bind=$bind places=$places_usado threads=$threads ==="
                        printf "%s\n\n" "$EXEC_OUT"
                    } >> "$AFF_FILE"
                elif [[ "$MODO" == "bateria" && "$LOG_AFINIDADE" == "1" && "$primeiro_combo" -eq 1 && "$WARMUP" -eq 0 && "$r" -eq 1 ]]; then
                    {
                        echo "=== Afinidade (rep 1) | grafo=$grafo bind=$bind places=$places_usado threads=$threads ==="
                        printf "%s\n\n" "$EXEC_OUT"
                    } >> "$AFF_FILE"
                    export OMP_DISPLAY_AFFINITY=FALSE
                    export OMP_DISPLAY_ENV=FALSE
                fi

                {
                    echo "=== grafo=$grafo | bind=$bind | places=$places_usado | threads=$threads | rep=$r | rc=$EXEC_RC | wall=${EXEC_WALL}s ==="
                    printf "%s\n\n" "$EXEC_OUT"
                } >> "$LOG_FILE"

                resumo_csv=$(csv_escape "$EXEC_OUT")
                printf "%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s\n" \
                    "$JOB_ID" "$PARTICAO" "$NO_EXEC" "$MODO" "$grafo" \
                    "$bind" "$places_usado" "$threads" "$WAIT_POLICY" \
                    "$r" "$EXEC_RC" "$EXEC_WALL" "$resumo_csv" >> "$CSV_FILE"
            done

            primeiro_combo=0
        done
    done
done

echo ""
echo "=== Bateria concluida ==="
echo "Arquivos gerados em $OUT_DIR:"
echo "  - $OUT_DIR/topologia.txt"
echo "  - $CSV_FILE"
echo "  - $LOG_FILE"
if [[ -f "$AFF_FILE" ]]; then
    echo "  - $AFF_FILE"
fi
