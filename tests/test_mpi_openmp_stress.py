#!/usr/bin/env python3
from pathlib import Path
import random
import tempfile

import test_mpi_openmp as tests


def main():
    tests.CONFIGS = [(1, 1), (2, 4), (5, 2)]
    rng = random.Random(20261128)
    n = 50000
    graph = [sorted({(v + 1) % n} | {rng.randrange(n) for _ in range(8)}) for v in range(n)]
    with tempfile.TemporaryDirectory(prefix='bfs-mpi-stress-') as temporary:
        directory = Path(temporary)
        total = tests.check_case(directory, '50000_vertices', graph, True, n - 1)
        path = [[v + 1] for v in range(4096)] + [[]]
        total += tests.check_case(directory, '4097_niveis', path, True, 0)
    print(f'OK: {total} execucoes MPI adicionais com grafo maior e caminho profundo.', flush=True)


if __name__ == '__main__':
    main()
