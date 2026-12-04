#!/usr/bin/env python3
"""Gera graficos comparativos e tabelas resumo a partir dos CSVs coletados no NPAD."""

import csv
import os
import statistics
from collections import defaultdict
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np


ROOT = Path(__file__).resolve().parents[1]
INPUT_DIR = ROOT / "resultados"
OUT_DIR = INPUT_DIR / "graficos"

GRAFOS = [
    ("roadNet-CA.csr.bin", "roadNet-CA\n(555 níveis)", "roadNet-CA (555 níveis)"),
    ("soc-LiveJournal1.csr.bin", "LiveJournal\n(12 níveis)", "soc-LiveJournal1 (12 níveis)"),
    ("soc-LiveJournal1-dirigido.csr.bin", "LiveJournal dir.\n(15 níveis)", "soc-LiveJournal1-dir (15 níveis)"),
    ("com-orkut.ungraph.csr.bin", "Orkut\n(8 níveis)", "com-orkut (8 níveis)"),
]

CORES = {
    "seq": "#4A5568",
    "mpi": "#0072B2",
    "omp_gpu": "#E69F00",
    "cuda_simples": "#009E73",
    "cuda_fronteira": "#D55E00",
    "h2d": "#56B4E9",
    "bfs": "#009E73",
    "d2h": "#CC79A7",
    "comp": "#2B6CB0",
    "col": "#ED8936",
}


def configurar_estilo():
    plt.rcParams.update({
        "figure.facecolor": "white",
        "axes.facecolor": "white",
        "axes.edgecolor": "#CBD5E0",
        "axes.linewidth": 0.9,
        "axes.grid": True,
        "axes.axisbelow": True,
        "grid.color": "#E2E8F0",
        "grid.linestyle": "-",
        "grid.linewidth": 0.8,
        "font.family": "sans-serif",
        "font.sans-serif": ["DejaVu Sans", "Arial", "Helvetica"],
        "font.size": 10,
        "axes.titlesize": 11.5,
        "axes.titleweight": "bold",
        "axes.labelsize": 10,
        "xtick.labelsize": 9,
        "ytick.labelsize": 9,
        "legend.fontsize": 9,
        "legend.frameon": True,
        "legend.facecolor": "white",
        "legend.edgecolor": "#E2E8F0",
        "savefig.dpi": 300,
        "savefig.bbox": "tight",
        "savefig.pad_inches": 0.18,
    })


def limpar_eixos(ax):
    ax.spines["top"].set_visible(False)
    ax.spines["right"].set_visible(False)
    ax.xaxis.grid(False)


def carregar_csv(caminho):
    with caminho.open(newline="", encoding="utf-8") as f:
        return list(csv.DictReader(f))


def resumo(vals):
    return {
        "n": len(vals),
        "mean": statistics.mean(vals),
        "median": statistics.median(vals),
        "std": statistics.stdev(vals) if len(vals) > 1 else 0.0,
        "min": min(vals),
        "max": max(vals),
    }


def carregar_dados():
    seq_rows = carregar_csv(INPUT_DIR / "sequencial.csv")
    mpi_rows = carregar_csv(INPUT_DIR / "mpi_openmp.csv")
    omp_rows = carregar_csv(INPUT_DIR / "openmp_gpu.csv")
    cuda_rows = carregar_csv(INPUT_DIR / "cuda.csv")

    seq = {}
    seq_raw = defaultdict(list)
    meta = {}
    for r in seq_rows:
        g = os.path.basename(r["grafo"])
        seq_raw[g].append(float(r["tempo_bfs_s"]) * 1000.0)
        meta[g] = {
            "dirigido": int(r["dirigido"]),
            "n_vertices": int(r["n_vertices"]),
            "m_arcos": int(r["m_arcos"]),
            "alcancados": int(r["alcancados"]),
            "niveis": int(r["niveis"]),
        }
    for g, vals in seq_raw.items():
        seq[g] = resumo(vals)

    gpu = {}
    gpu_raw = defaultdict(lambda: {"bfs": [], "h2d": [], "d2h": []})
    for r in omp_rows + cuda_rows:
        g = os.path.basename(r["grafo"])
        v = r["versao"]
        gpu_raw[(v, g)]["bfs"].append(float(r["tempo_bfs_s"]) * 1000.0)
        gpu_raw[(v, g)]["h2d"].append(float(r["tempo_copia_h2d_s"]) * 1000.0)
        gpu_raw[(v, g)]["d2h"].append(float(r["tempo_copia_d2h_s"]) * 1000.0)
    for key, d in gpu_raw.items():
        bfs_s = resumo(d["bfs"])
        h2d_s = resumo(d["h2d"])
        d2h_s = resumo(d["d2h"])
        gpu[key] = {
            **bfs_s,
            "h2d": h2d_s["mean"],
            "d2h": d2h_s["mean"],
            "total": h2d_s["mean"] + bfs_s["mean"] + d2h_s["mean"],
        }

    mpi = {}
    mpi_raw = defaultdict(lambda: {"bfs": [], "col": []})
    for r in mpi_rows:
        g = os.path.basename(r["grafo"])
        key = (g, int(r["nos"]), int(r["processos"]), int(r["threads"]))
        mpi_raw[key]["bfs"].append(float(r["tempo_bfs_s"]) * 1000.0)
        mpi_raw[key]["col"].append(float(r["tempo_coletivas_s"]) * 1000.0)
    for key, d in mpi_raw.items():
        bfs_s = resumo(d["bfs"])
        col_s = resumo(d["col"])
        comp_mean = max(0.0, bfs_s["mean"] - col_s["mean"])
        mpi[key] = {
            **bfs_s,
            "col_mean": col_s["mean"],
            "col_std": col_s["std"],
            "comp_mean": comp_mean,
            "col_pct": (100.0 * col_s["mean"] / bfs_s["mean"]) if bfs_s["mean"] > 0 else 0.0,
        }

    return meta, seq, gpu, mpi


def fmt_ms(v):
    if v >= 100:
        return f"{v:.0f}"
    if v >= 10:
        return f"{v:.1f}"
    return f"{v:.2f}"


def grafico_01_tempo_bfs(seq, gpu, mpi):
    fig, ax = plt.subplots(figsize=(12.2, 5.8))
    limpar_eixos(ax)

    series = [
        ("Sequencial (CPU)", CORES["seq"], [seq[g]["mean"] for g, _, _ in GRAFOS], [seq[g]["std"] for g, _, _ in GRAFOS]),
        ("MPI+OpenMP (32×1, 1 nó)", CORES["mpi"], [mpi[(g, 1, 32, 1)]["mean"] for g, _, _ in GRAFOS], [mpi[(g, 1, 32, 1)]["std"] for g, _, _ in GRAFOS]),
        ("OpenMP GPU (V100)", CORES["omp_gpu"], [gpu[("openmp-gpu", g)]["mean"] for g, _, _ in GRAFOS], [gpu[("openmp-gpu", g)]["std"] for g, _, _ in GRAFOS]),
        ("CUDA Simples (V100)", CORES["cuda_simples"], [gpu[("cuda-simples", g)]["mean"] for g, _, _ in GRAFOS], [gpu[("cuda-simples", g)]["std"] for g, _, _ in GRAFOS]),
        ("CUDA Fronteira (V100)", CORES["cuda_fronteira"], [gpu[("cuda-fronteira", g)]["mean"] for g, _, _ in GRAFOS], [gpu[("cuda-fronteira", g)]["std"] for g, _, _ in GRAFOS]),
    ]

    x = np.arange(len(GRAFOS))
    width = 0.16
    offsets = (np.arange(len(series)) - (len(series) - 1) / 2.0) * width

    for idx, (label, cor, vals, errs) in enumerate(series):
        bars = ax.bar(
            x + offsets[idx], vals, width, yerr=errs, capsize=2.5,
            label=label, color=cor, edgecolor="white", linewidth=0.6,
            error_kw={"elinewidth": 1.0, "ecolor": "#2D3748"},
        )
        for bar, val, err in zip(bars, vals, errs):
            top = val + err
            ax.text(
                bar.get_x() + bar.get_width() / 2.0,
                top * 1.12,
                fmt_ms(val),
                ha="center", va="bottom", fontsize=7.5, fontweight="bold", color="#1A202C",
                rotation=0,
            )

    ax.set_yscale("log")
    ax.set_ylim(5, 3200)
    ax.set_xticks(x)
    ax.set_xticklabels([short for _, short, _ in GRAFOS], fontsize=10)
    ax.set_ylabel("Tempo médio da BFS (ms) — escala log")
    ax.set_title("Comparação Geral de Desempenho — Tempo Puro da BFS (menor é melhor)", pad=26, fontsize=13)
    fig.text(
        0.5, 0.915,
        "Média ± desvio-padrão de 10 execuções após aquecimento (CPU: Intel 128 GB • GPU: Tesla V100-SXM2-16GB)",
        ha="center", fontsize=9.5, color="#4A5568",
    )
    ax.legend(loc="upper left", ncol=3, frameon=True)

    fig.savefig(OUT_DIR / "01_comparacao_tempo_bfs.png")
    plt.close(fig)


def grafico_02_speedup_geral(seq, gpu, mpi):
    fig, ax = plt.subplots(figsize=(11.8, 5.6))
    limpar_eixos(ax)

    series = [
        ("MPI+OpenMP (32×1, 1 nó)", CORES["mpi"], [seq[g]["mean"] / mpi[(g, 1, 32, 1)]["mean"] for g, _, _ in GRAFOS]),
        ("OpenMP GPU (V100)", CORES["omp_gpu"], [seq[g]["mean"] / gpu[("openmp-gpu", g)]["mean"] for g, _, _ in GRAFOS]),
        ("CUDA Simples (V100)", CORES["cuda_simples"], [seq[g]["mean"] / gpu[("cuda-simples", g)]["mean"] for g, _, _ in GRAFOS]),
        ("CUDA Fronteira (V100)", CORES["cuda_fronteira"], [seq[g]["mean"] / gpu[("cuda-fronteira", g)]["mean"] for g, _, _ in GRAFOS]),
    ]

    x = np.arange(len(GRAFOS))
    width = 0.19
    offsets = (np.arange(len(series)) - (len(series) - 1) / 2.0) * width

    max_sp = max(max(vals) for _, _, vals in series)
    for idx, (label, cor, vals) in enumerate(series):
        bars = ax.bar(
            x + offsets[idx], vals, width, label=label, color=cor,
            edgecolor="white", linewidth=0.6,
        )
        for bar, val in zip(bars, vals):
            ax.text(
                bar.get_x() + bar.get_width() / 2.0,
                val + max_sp * 0.015,
                f"{val:.1f}×",
                ha="center", va="bottom", fontsize=8, fontweight="bold", color="#1A202C",
            )

    ax.axhline(1.0, color=CORES["seq"], linestyle="--", linewidth=1.2, label="Baseline Sequencial (1,0×)")
    ax.set_ylim(0, max_sp * 1.18)
    ax.set_xticks(x)
    ax.set_xticklabels([short for _, short, _ in GRAFOS], fontsize=10)
    ax.set_ylabel("Speedup sobre o Sequencial (T_seq / T_par)")
    ax.set_title("Speedup Geral em Relação ao Sequencial (maior é melhor)", pad=26, fontsize=13)
    fig.text(
        0.5, 0.915,
        "Calculado com a média de 10 execuções após aquecimento (tempo puro da BFS)",
        ha="center", fontsize=9.5, color="#4A5568",
    )
    ax.legend(loc="upper left", ncol=3)

    fig.savefig(OUT_DIR / "02_speedup_geral.png")
    plt.close(fig)


def grafico_03_gpu_decomposicao(seq, gpu):
    fig, axes = plt.subplots(2, 2, figsize=(12.0, 8.2))
    versoes = [
        ("openmp-gpu", "OpenMP GPU"),
        ("cuda-simples", "CUDA\nSimples"),
        ("cuda-fronteira", "CUDA\nFronteira"),
    ]

    for ax, (g, _, titulo) in zip(axes.flat, GRAFOS):
        limpar_eixos(ax)
        h2d = np.array([gpu[(v, g)]["h2d"] for v, _ in versoes])
        bfs = np.array([gpu[(v, g)]["mean"] for v, _ in versoes])
        d2h = np.array([gpu[(v, g)]["d2h"] for v, _ in versoes])
        tot = h2d + bfs + d2h
        x = np.arange(len(versoes))

        ax.bar(x, h2d, width=0.52, label="Cópia H2D (CPU → GPU)", color=CORES["h2d"], edgecolor="white")
        ax.bar(x, bfs, width=0.52, bottom=h2d, label="BFS (kernels na GPU)", color=CORES["bfs"], edgecolor="white")
        ax.bar(x, d2h, width=0.52, bottom=h2d + bfs, label="Cópia D2H (GPU → CPU)", color=CORES["d2h"], edgecolor="white")

        seq_ms = seq[g]["mean"]
        ax.axhline(seq_ms, color=CORES["seq"], linestyle="--", linewidth=1.3, zorder=2, label=f"Sequencial CPU ({seq_ms:.1f} ms)")

        ymax = max(max(tot), seq_ms) * 1.26
        ax.set_ylim(0, ymax)
        for idx, t in enumerate(tot):
            ax.text(
                x[idx], t + ymax * 0.02,
                f"Total: {fmt_ms(t)} ms\n(BFS: {fmt_ms(bfs[idx])} ms)",
                ha="center", va="bottom", fontsize=8, fontweight="bold", color="#1A202C",
                zorder=5, bbox={"boxstyle": "round,pad=0.15", "facecolor": "white", "edgecolor": "none", "alpha": 0.85},
            )

        ax.set_xticks(x)
        ax.set_xticklabels([lbl for _, lbl in versoes], fontsize=9.5)
        ax.set_ylabel("Tempo (ms)")
        ax.set_title(titulo)

    handles, labels = axes.flat[0].get_legend_handles_labels()
    # Ajustar texto da linha sequencial na legenda global
    labels_global = [lbl if not lbl.startswith("Sequencial") else "Sequencial CPU (referência por grafo)" for lbl in labels]
    fig.suptitle("GPU (Tesla V100) — Decomposição do Tempo: Transferências vs BFS", fontsize=13.5, fontweight="bold", y=0.98)
    fig.legend(handles, labels_global, loc="upper center", bbox_to_anchor=(0.5, 0.935), ncol=4)
    fig.tight_layout(rect=[0, 0, 1, 0.885])
    fig.savefig(OUT_DIR / "03_gpu_decomposicao_transferencias.png")
    plt.close(fig)


def grafico_04_mpi_tradeoff_32cores(seq, mpi):
    fig, axes = plt.subplots(2, 2, figsize=(12.6, 8.4))
    configs = [(1, 32), (2, 16), (4, 8), (8, 4), (16, 2), (32, 1)]
    xlabels = [f"{p}×{t}" for p, t in configs]

    for ax, (g, _, titulo) in zip(axes.flat, GRAFOS):
        limpar_eixos(ax)
        comp = np.array([mpi[(g, 1, p, t)]["comp_mean"] for p, t in configs])
        col = np.array([mpi[(g, 1, p, t)]["col_mean"] for p, t in configs])
        tot = np.array([mpi[(g, 1, p, t)]["mean"] for p, t in configs])
        pct = np.array([mpi[(g, 1, p, t)]["col_pct"] for p, t in configs])
        x = np.arange(len(configs))

        ax.bar(x, comp, width=0.56, label="Computação local + empacotamento", color=CORES["comp"], edgecolor="white")
        ax.bar(x, col, width=0.56, bottom=comp, label="Comunicação coletiva MPI (Alltoall/v + Allreduce)", color=CORES["col"], edgecolor="white")

        seq_ms = seq[g]["mean"]
        ax.axhline(seq_ms, color=CORES["seq"], linestyle="--", linewidth=1.3, zorder=2, label="Sequencial (1 core)")

        ymax = max(max(tot), seq_ms) * 1.26
        ax.set_ylim(0, ymax)
        for idx in range(len(configs)):
            ax.text(
                x[idx], tot[idx] + ymax * 0.02,
                f"{fmt_ms(tot[idx])}\n({pct[idx]:.0f}%)",
                ha="center", va="bottom", fontsize=7.8, fontweight="bold", color="#1A202C",
                zorder=5, bbox={"boxstyle": "round,pad=0.15", "facecolor": "white", "edgecolor": "none", "alpha": 0.85},
            )

        ax.set_xticks(x)
        ax.set_xticklabels(xlabels, fontsize=9)
        ax.set_xlabel("Configuração (processos MPI × threads OpenMP)")
        ax.set_ylabel("Tempo BFS (ms)")
        ax.set_title(titulo)

    handles, labels = axes.flat[0].get_legend_handles_labels()
    fig.suptitle("MPI + OpenMP em 1 Nó (32 Cores Físicos) — Trade-off Processos × Threads", fontsize=13.5, fontweight="bold", y=0.98)
    fig.text(0.5, 0.942, "Rótulos acima das barras: tempo total em ms e (% gasto em coletivas MPI)", ha="center", fontsize=9.5, color="#4A5568")
    fig.legend(handles, labels, loc="upper center", bbox_to_anchor=(0.5, 0.915), ncol=3)
    fig.tight_layout(rect=[0, 0, 1, 0.865])
    fig.savefig(OUT_DIR / "04_mpi_openmp_tradeoff_32cores.png")
    plt.close(fig)


def grafico_05_mpi_escalabilidade_1no(seq, mpi):
    fig, axes = plt.subplots(2, 2, figsize=(12.2, 8.2))
    esc_cfgs = [
        (1, 1, "1\n(1×1)"),
        (1, 2, "2\n(1×2)"),
        (1, 4, "4\n(1×4)"),
        (2, 4, "8\n(2×4)"),
        (2, 8, "16\n(2×8)"),
        (2, 16, "32\n(2×16)"),
    ]

    for ax, (g, _, titulo) in zip(axes.flat, GRAFOS):
        limpar_eixos(ax)
        x = np.arange(len(esc_cfgs))
        means = [mpi[(g, 1, p, t)]["mean"] for p, t, _ in esc_cfgs]
        stds = [mpi[(g, 1, p, t)]["std"] for p, t, _ in esc_cfgs]
        best_32 = mpi[(g, 1, 32, 1)]["mean"]
        best_32_std = mpi[(g, 1, 32, 1)]["std"]
        seq_ms = seq[g]["mean"]

        ax.errorbar(
            x, means, yerr=stds, marker="o", markersize=6.5, linewidth=2.2,
            capsize=3.5, color=CORES["mpi"], label="Escalabilidade híbrida (1×1 → 2×16)",
        )
        ax.errorbar(
            [x[-1]], [best_32], yerr=[best_32_std], marker="*", markersize=12,
            linestyle="none", capsize=3.5, color=CORES["cuda_fronteira"],
            label="Melhor config em 32 cores (32×1)", zorder=5,
        )
        ax.axhline(seq_ms, color=CORES["seq"], linestyle="--", linewidth=1.3, label="Sequencial (1 core)")

        ymax = max(max(m + s for m, s in zip(means, stds)), seq_ms) * 1.20
        ax.set_ylim(0, ymax)
        for xi, m, sd in zip(x, means, stds):
            ax.text(
                xi, m + sd + ymax * 0.025, fmt_ms(m),
                ha="center", va="bottom", fontsize=8, fontweight="bold", color=CORES["mpi"],
                zorder=5, bbox={"boxstyle": "round,pad=0.12", "facecolor": "white", "edgecolor": "none", "alpha": 0.85},
            )
        ax.text(
            x[-1] - 0.12, best_32 - ymax * 0.055, f"32×1: {fmt_ms(best_32)} ms",
            ha="right", va="top", fontsize=8, fontweight="bold", color=CORES["cuda_fronteira"],
            zorder=5, bbox={"boxstyle": "round,pad=0.12", "facecolor": "white", "edgecolor": "none", "alpha": 0.85},
        )

        ax.set_xticks(x)
        ax.set_xticklabels([lbl for _, _, lbl in esc_cfgs], fontsize=9)
        ax.set_xlabel("Cores físicos (processos × threads)")
        ax.set_ylabel("Tempo BFS (ms)")
        ax.set_title(titulo)

    handles, labels = axes.flat[0].get_legend_handles_labels()
    fig.suptitle("MPI + OpenMP — Escalabilidade em 1 Nó (1 a 32 Cores Físicos)", fontsize=13.5, fontweight="bold", y=0.98)
    fig.legend(handles, labels, loc="upper center", bbox_to_anchor=(0.5, 0.935), ncol=3)
    fig.tight_layout(rect=[0, 0, 1, 0.885])
    fig.savefig(OUT_DIR / "05_mpi_openmp_escalabilidade_1no.png")
    plt.close(fig)


def grafico_06_mpi_multino(seq, mpi):
    fig, axes = plt.subplots(2, 2, figsize=(12.0, 8.2))
    cfgs = [
        (1, 2, 16, "1 nó (32c)\n2×16"),
        (2, 4, 16, "2 nós (64c)\n4×16"),
        (4, 8, 16, "4 nós (128c)\n8×16"),
    ]

    for ax, (g, _, titulo) in zip(axes.flat, GRAFOS):
        limpar_eixos(ax)
        x = np.arange(len(cfgs))
        comp = np.array([mpi[(g, n, p, t)]["comp_mean"] for n, p, t, _ in cfgs])
        col = np.array([mpi[(g, n, p, t)]["col_mean"] for n, p, t, _ in cfgs])
        tot = np.array([mpi[(g, n, p, t)]["mean"] for n, p, t, _ in cfgs])
        pct = np.array([mpi[(g, n, p, t)]["col_pct"] for n, p, t, _ in cfgs])

        ax.bar(x, comp, width=0.48, label="Computação local + empacotamento", color=CORES["comp"], edgecolor="white")
        ax.bar(x, col, width=0.48, bottom=comp, label="Comunicação coletiva MPI (rede TCP)", color=CORES["col"], edgecolor="white")

        seq_ms = seq[g]["mean"]
        ax.axhline(seq_ms, color=CORES["seq"], linestyle="--", linewidth=1.3, zorder=2, label="Sequencial (1 core)")

        ymax = max(max(tot), seq_ms) * 1.26
        ax.set_ylim(0, ymax)
        for idx in range(len(cfgs)):
            ax.text(
                x[idx], tot[idx] + ymax * 0.02,
                f"{fmt_ms(tot[idx])} ms\n({pct[idx]:.0f}% coletivas)",
                ha="center", va="bottom", fontsize=8.2, fontweight="bold", color="#1A202C",
                zorder=5, bbox={"boxstyle": "round,pad=0.15", "facecolor": "white", "edgecolor": "none", "alpha": 0.85},
            )

        ax.set_xticks(x)
        ax.set_xticklabels([lbl for _, _, _, lbl in cfgs], fontsize=9.5)
        ax.set_ylabel("Tempo BFS (ms)")
        ax.set_title(titulo)

    handles, labels = axes.flat[0].get_legend_handles_labels()
    fig.suptitle("MPI + OpenMP — Escalabilidade Multi-Nó (2 Processos/Nó × 16 Threads)", fontsize=13.5, fontweight="bold", y=0.98)
    fig.legend(handles, labels, loc="upper center", bbox_to_anchor=(0.5, 0.935), ncol=3)
    fig.tight_layout(rect=[0, 0, 1, 0.885])
    fig.savefig(OUT_DIR / "06_mpi_openmp_multino.png")
    plt.close(fig)


def salvar_resumos(meta, seq, gpu, mpi):
    csv_path = OUT_DIR / "resumo_metricas.csv"
    md_path = OUT_DIR / "resumo_metricas.md"

    linhas_csv = []
    for g, _, titulo in GRAFOS:
        s_mean = seq[g]["mean"]
        linhas_csv.append({
            "grafo": g, "versao": "sequencial", "config": "1x1 (1 no)",
            "bfs_media_ms": f"{s_mean:.4f}", "bfs_dp_ms": f"{seq[g]['std']:.4f}",
            "bfs_mediana_ms": f"{seq[g]['median']:.4f}", "speedup": "1.00",
            "extra": "",
        })
        for key in sorted([k for k in mpi if k[0] == g], key=lambda k: (k[1], k[2] * k[3], k[2])):
            _, n, p, t = key
            m = mpi[key]
            linhas_csv.append({
                "grafo": g, "versao": "mpi-openmp", "config": f"{n}n {p}x{t} ({p*t}c)",
                "bfs_media_ms": f"{m['mean']:.4f}", "bfs_dp_ms": f"{m['std']:.4f}",
                "bfs_mediana_ms": f"{m['median']:.4f}", "speedup": f"{s_mean / m['mean']:.2f}",
                "extra": f"coletivas={m['col_mean']:.2f}ms ({m['col_pct']:.1f}%)",
            })
        for v in ("openmp-gpu", "cuda-simples", "cuda-fronteira"):
            m = gpu[(v, g)]
            linhas_csv.append({
                "grafo": g, "versao": v, "config": "Tesla V100",
                "bfs_media_ms": f"{m['mean']:.4f}", "bfs_dp_ms": f"{m['std']:.4f}",
                "bfs_mediana_ms": f"{m['median']:.4f}", "speedup": f"{s_mean / m['mean']:.2f}",
                "extra": f"H2D={m['h2d']:.2f}ms; D2H={m['d2h']:.2f}ms; total={m['total']:.2f}ms",
            })

    with csv_path.open("w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=list(linhas_csv[0].keys()))
        writer.writeheader()
        writer.writerows(linhas_csv)

    with md_path.open("w", encoding="utf-8") as f:
        f.write("# Resumo das Métricas Oficiais (NPAD)\n\n")
        f.write("- **Protocolo:** `-O3`, origem `0`, 1 aquecimento validado + 10 repetições medidas.\n")
        f.write("- **CPU:** partição `intel-128` (2 sockets × 16 cores físicos = 32 cores/nó, Open MPI 4.1.6 TCP).\n")
        f.write("- **GPU:** partição `gpu-8-v100` (Tesla V100-SXM2-16GB, CUDA 12.6 / NVHPC 24.11).\n\n")
        f.write("## Comparação Geral (tempo puro da BFS em ms, média ± DP)\n\n")
        f.write("| Grafo | Vértices | Arcos | Alcançados | Níveis | Sequencial | MPI+OMP (32×1) | OpenMP GPU | CUDA Simples | CUDA Fronteira |\n")
        f.write("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|\n")
        for g, _, _ in GRAFOS:
            mt = meta[g]
            s = seq[g]
            mp = mpi[(g, 1, 32, 1)]
            og = gpu[("openmp-gpu", g)]
            cs = gpu[("cuda-simples", g)]
            cf = gpu[("cuda-fronteira", g)]
            f.write(
                f"| `{g}` | {mt['n_vertices']:,} | {mt['m_arcos']:,} | {mt['alcancados']:,} | {mt['niveis']} | "
                f"{s['mean']:.2f} ± {s['std']:.2f} | "
                f"{mp['mean']:.2f} ± {mp['std']:.2f} ({s['mean']/mp['mean']:.2f}×) | "
                f"{og['mean']:.2f} ± {og['std']:.2f} ({s['mean']/og['mean']:.1f}×) | "
                f"{cs['mean']:.2f} ± {cs['std']:.2f} ({s['mean']/cs['mean']:.1f}×) | "
                f"{cf['mean']:.2f} ± {cf['std']:.2f} ({s['mean']/cf['mean']:.1f}×) |\n"
            )


def main():
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    configurar_estilo()
    meta, seq, gpu, mpi = carregar_dados()

    grafico_01_tempo_bfs(seq, gpu, mpi)
    grafico_02_speedup_geral(seq, gpu, mpi)
    grafico_03_gpu_decomposicao(seq, gpu)
    grafico_04_mpi_tradeoff_32cores(seq, mpi)
    grafico_05_mpi_escalabilidade_1no(seq, mpi)
    grafico_06_mpi_multino(seq, mpi)
    salvar_resumos(meta, seq, gpu, mpi)

    print("Graficos e resumos gerados em:", OUT_DIR)
    for p in sorted(OUT_DIR.iterdir()):
        print(f" - {p.name} ({p.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
