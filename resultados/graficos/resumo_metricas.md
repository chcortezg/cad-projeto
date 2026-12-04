# Resumo das Métricas Oficiais (NPAD)

- **Protocolo:** `-O3`, origem `0`, 1 aquecimento validado + 10 repetições medidas.
- **CPU:** partição `intel-128` (2 sockets × 16 cores físicos = 32 cores/nó, Open MPI 4.1.6 TCP).
- **GPU:** partição `gpu-8-v100` (Tesla V100-SXM2-16GB, CUDA 12.6 / NVHPC 24.11).

## Comparação Geral (tempo puro da BFS em ms, média ± DP)

| Grafo | Vértices | Arcos | Alcançados | Níveis | Sequencial | MPI+OMP (32×1) | OpenMP GPU | CUDA Simples | CUDA Fronteira |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `roadNet-CA.csr.bin` | 1,965,206 | 5,533,214 | 1,957,027 | 555 | 70.84 ± 2.48 | 38.00 ± 0.19 (1.86×) | 52.54 ± 1.06 (1.3×) | 18.10 ± 1.08 (3.9×) | 12.13 ± 0.04 (5.8×) |
| `soc-LiveJournal1.csr.bin` | 4,847,571 | 85,702,474 | 4,843,953 | 12 | 579.96 ± 63.70 | 396.08 ± 0.93 (1.46×) | 16.85 ± 0.04 (34.4×) | 19.73 ± 0.02 (29.4×) | 51.19 ± 0.19 (11.3×) |
| `soc-LiveJournal1-dirigido.csr.bin` | 4,847,571 | 68,475,391 | 4,400,347 | 15 | 489.59 ± 0.72 | 295.23 ± 1.81 (1.66×) | 14.17 ± 0.04 (34.6×) | 16.27 ± 0.01 (30.1×) | 38.02 ± 0.08 (12.9×) |
| `com-orkut.ungraph.csr.bin` | 3,072,441 | 234,370,166 | 3,072,441 | 8 | 951.26 ± 12.81 | 709.37 ± 0.52 (1.34×) | 42.86 ± 0.11 (22.2×) | 34.80 ± 0.53 (27.3×) | 94.76 ± 0.38 (10.0×) |
