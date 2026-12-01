#!/usr/bin/env python3
import collections
import csv
import os
from pathlib import Path
import struct
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
PROGRAM = Path(os.environ.get(
    'BFS_OPENMP_PROGRAM', ROOT / 'outputs' / 'bfs-openmp-gpu'
)).resolve()


def write_csr(path, n, edges):
    rows = [[] for _ in range(n)]
    for source, target in edges:
        rows[source].append(target)

    offsets = [0]
    neighbors = []
    for row in rows:
        neighbors.extend(row)
        offsets.append(len(neighbors))

    path.write_bytes(
        struct.pack('=8sIIqq', b'BFSCSR1\0', 1, 0, n, len(neighbors))
        + struct.pack(f'={len(offsets)}q', *offsets)
        + (struct.pack(f'={len(neighbors)}i', *neighbors) if neighbors else b'')
    )


def reference_distances(n, edges, source):
    graph = [[] for _ in range(n)]
    for u, v in edges:
        graph[u].append(v)

    distances = [-1] * n
    distances[source] = 0
    queue = collections.deque([source])
    while queue:
        vertex = queue.popleft()
        for neighbor in graph[vertex]:
            if distances[neighbor] == -1:
                distances[neighbor] = distances[vertex] + 1
                queue.append(neighbor)
    return distances


def execute(*args, success=True):
    result = subprocess.run(
        [str(PROGRAM), *map(str, args)],
        capture_output=True,
        text=True,
        timeout=30,
        check=False,
    )
    if (result.returncode == 0) != success:
        raise AssertionError(
            f'Codigo {result.returncode}: {result.args}\n'
            f'{result.stdout}\n{result.stderr}'
        )
    return result


def read_distances(path):
    with path.open(newline='') as stream:
        rows = list(csv.DictReader(stream))
    assert [int(row['vertice']) for row in rows] == list(range(len(rows)))
    return [int(row['distancia']) for row in rows]


def main():
    cases = [
        ('caminho', 7, [(i, i + 1) for i in range(6)], 0),
        ('multiplos_caminhos', 6,
         [(0, 1), (0, 2), (1, 3), (2, 3), (3, 4)], 0),
        ('ciclo_e_lacos', 5,
         [(0, 0), (0, 1), (1, 2), (2, 0), (2, 3), (3, 4)], 2),
        ('sem_arestas', 4, [], 3),
        ('sem_saida', 4, [(1, 0), (1, 2), (2, 3)], 0),
    ]

    with tempfile.TemporaryDirectory(prefix='bfs-openmp-offload-') as temporary:
        directory = Path(temporary)
        for name, n, edges, source in cases:
            graph = directory / f'{name}.csr.bin'
            output = directory / f'{name}-distancias.csv'
            write_csr(graph, n, edges)
            result = execute(graph, source, '--validar', '--distancias', output)
            assert 'validacao: OK' in result.stdout, (name, result.stdout)
            assert read_distances(output) == reference_distances(n, edges, source), name
            print(f'OK: {name}, origem={source}', flush=True)

        valid = directory / 'valido.csr.bin'
        write_csr(valid, 3, [(0, 1), (1, 2)])
        execute(valid, 3, success=False)
        original = valid.read_bytes()
        execute(valid, '--distancias', valid, success=False)
        assert valid.read_bytes() == original

        malformed = directory / 'malformado.csr.bin'
        malformed.write_bytes(b'nao e um CSR')
        execute(malformed, success=False)

    print(f'Todos os testes OpenMP offload passaram ({len(cases) + 3}).')


if __name__ == '__main__':
    main()
