#!/usr/bin/env python3
import collections
import csv
import os
from pathlib import Path
import random
import shlex
import signal
import struct
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
PROGRAM = Path(os.environ.get('BFS_PROGRAM', ROOT / 'outputs/mpi-openmp')).resolve()
REFERENCE = ROOT / 'outputs/referencia-sequencial'
MPI = shlex.split(os.environ.get('MPIEXEC', 'mpirun'))
MPI_FLAGS = shlex.split(os.environ.get('MPIEXEC_FLAGS', '--oversubscribe --bind-to none'))
TIMEOUT = int(os.environ.get('BFS_TEST_TIMEOUT', '30'))
CONFIGS = [(p, t) for p in (1, 2, 3, 5) for t in (1, 2, 4)]
if os.environ.get('BFS_TEST_CONFIGS'):
    CONFIGS = [tuple(map(int, item.split('x'))) for item in os.environ['BFS_TEST_CONFIGS'].split(',')]
    assert all(len(config) == 2 and min(config) > 0 for config in CONFIGS)


def execute(command, threads=1, success=True):
    env = dict(os.environ, OMP_NUM_THREADS=str(threads), OMP_DYNAMIC='FALSE')
    process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                               universal_newlines=True, env=env, start_new_session=True)
    try:
        stdout, stderr = process.communicate(timeout=TIMEOUT)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        process.communicate()
        raise AssertionError(f'Tempo limite excedido: {command}') from None
    if (process.returncode == 0) != success:
        raise AssertionError(f'Codigo {process.returncode}: {command}\n{stdout}\n{stderr}')
    if success and ('runtime error:' in stderr or 'ERROR: AddressSanitizer' in stderr):
        raise AssertionError(stderr)
    return stdout, stderr


def mpi(graph, processes, *args, threads=1, success=True):
    return execute(MPI + MPI_FLAGS + ['-np', str(processes), str(PROGRAM), str(graph)]
                   + list(map(str, args)), threads, success)


def adjacency(n, edges, directed):
    graph = [set() for _ in range(n)]
    for u, v in edges:
        graph[u].add(v)
        if not directed:
            graph[v].add(u)
    return [sorted(neighbors) for neighbors in graph]


def write_csr(path, graph, directed=True):
    offsets = [0]
    neighbors = []
    for row in graph:
        neighbors.extend(row)
        offsets.append(len(neighbors))
    path.write_bytes(struct.pack('=8sIIqq', b'BFSCSR1\0', 1, 0 if directed else 1,
                                 len(graph), len(neighbors))
                     + struct.pack(f'={len(offsets)}q', *offsets)
                     + struct.pack(f'={len(neighbors)}i', *neighbors))


def distances(graph, source):
    result = [-1] * len(graph)
    result[source] = 0
    queue = collections.deque([source])
    while queue:
        u = queue.popleft()
        for v in graph[u]:
            if result[v] == -1:
                result[v] = result[u] + 1
                queue.append(v)
    return result


def read_distances(path):
    with path.open(newline='') as stream:
        rows = list(csv.DictReader(stream))
    assert [int(row['vertice']) for row in rows] == list(range(len(rows)))
    return [int(row['distancia']) for row in rows]


def check_case(directory, name, graph, directed, source):
    path = directory / f'{name}.bin'
    write_csr(path, graph, directed)
    expected = distances(graph, source)
    if source == 0:
        stdout, _ = execute([str(REFERENCE), str(path)])
        assert list(map(int, stdout.split())) == expected, name
    for processes, threads in CONFIGS:
        output = directory / 'distancias.csv'
        metrics = directory / 'metricas.csv'
        if metrics.exists():
            metrics.unlink()
        stdout, _ = mpi(path, processes, source, '--validar', '--distancias', output,
                        '--csv', metrics, threads=threads)
        assert 'validacao: OK' in stdout
        assert read_distances(output) == expected, (name, processes, threads, source)
        with metrics.open(newline='') as stream:
            rows = list(csv.DictReader(stream))
        assert len(rows) == 1
        row = rows[0]
        assert int(row['processos']) == processes
        assert int(row['threads']) == threads
        assert int(row['fonte']) == source
        assert int(row['n_vertices']) == len(graph)
        assert int(row['m_arcos']) == sum(map(len, graph))
        assert int(row['dirigido']) == directed
        assert int(row['alcancados']) == sum(d >= 0 for d in expected)
        assert int(row['niveis']) == max(expected) + 1
        assert row['grafo'] == str(path)
        assert 0 <= float(row['tempo_coletivas_s']) <= float(row['tempo_bfs_s'])
        assert float(row['tempo_carga_s']) >= 0
    print(f'OK: {name}, origem={source}, {len(CONFIGS)} configuracoes', flush=True)
    return len(CONFIGS)


def main():
    total = 0
    with tempfile.TemporaryDirectory(prefix='bfs-mpi-openmp-') as temporary:
        directory = Path(temporary)
        cases = [
            ('caminho', 7, [(i, i + 1) for i in range(6)], False, 0),
            ('caminho_origem_final', 7, [(i, i + 1) for i in range(6)], False, 6),
            ('estrela', 9, [(0, i) for i in range(1, 9)], False, 0),
            ('ciclo_dirigido', 7, [(i, (i + 1) % 7) for i in range(7)], True, 3),
            ('multiplos_caminhos', 5, [(0, 1), (0, 2), (1, 3), (2, 3), (3, 4)], True, 0),
            ('desconectado', 7, [(0, 1), (1, 2), (3, 4), (4, 5)], False, 0),
            ('origem_isolada', 7, [(0, 1), (1, 2), (3, 4)], False, 6),
            ('isolado', 1, [], False, 0),
            ('sem_arestas', 4, [], True, 2),
            ('sem_saida', 5, [(1, 0), (1, 2), (2, 3)], True, 0),
            ('lacos', 5, [(i, i) for i in range(5)] + [(0, 1), (1, 2)], True, 0),
            ('nome,"com_virgula', 3, [(0, 1)], True, 0),
            ('fronteira_larga', 1026, [(0, i) for i in range(1, 513)]
             + [(i, 513 + (i % 512)) for i in range(1, 513)]
             + [(i, 1025) for i in range(513, 1025)], True, 0),
            ('muitas_duplicatas', 514, [(0, i) for i in range(1, 513)]
             + [(i, 513) for i in range(1, 513)], True, 0),
        ]
        rng = random.Random(20261128)
        for i in range(6):
            n = 31 + i
            edges = [(u, v) for u in range(n) for v in range(n) if rng.random() < 0.09]
            cases.append((f'aleatorio_{i}', n, edges, bool(i % 2), 0 if i < 3 else n - 1))
        for name, n, edges, directed, source in cases:
            total += check_case(directory, name, adjacency(n, edges, directed), directed, source)

        total += check_case(directory, 'duplicatas_cruas', [[1, 1, 1], [2, 2], []], True, 0)

        original = directory / 'valido.bin'
        write_csr(original, [[1], [2], []])
        data = original.read_bytes()
        malformed = {
            'truncado': data[:-1],
            'sobrando': data + b'x',
            'assinatura': b'INVALID!' + data[8:],
            'versao': data[:8] + struct.pack('=I', 2) + data[12:],
            'flags': data[:12] + struct.pack('=I', 2) + data[16:],
            'n_zero': data[:16] + struct.pack('=q', 0) + data[24:],
            'm_negativo': data[:24] + struct.pack('=q', -1) + data[32:],
            'm_overflow': data[:24] + struct.pack('=q', 2**63 - 1) + data[32:],
            'offset_inicial': data[:32] + struct.pack('=q', 1) + data[40:],
            'offset_decrescente': data[:48] + struct.pack('=q', 0) + data[56:],
            'offset_final': data[:56] + struct.pack('=q', 1) + data[64:],
            'vizinho_negativo': data[:-4] + struct.pack('=i', -1),
            'vizinho_invalido': data[:-4] + struct.pack('=i', 3),
        }
        for name, content in malformed.items():
            path = directory / f'erro-{name}.bin'
            path.write_bytes(content)
            _, stderr = mpi(path, 5, '--validar', threads=2, success=False)
            assert 'processo ' in stderr, (name, stderr)
            total += 1
        for args in [('3',), ('-1',), ('1x',), ('2147483648',), ('--desconhecido',),
                     ('--csv',), ('--distancias',), ('0', '1'), ('--validar', '--validar')]:
            mpi(original, 3, *args, success=False)
            total += 1
        mpi(directory / 'inexistente.bin', 3, success=False)
        mpi(original, 3, '--distancias', original, success=False)
        alias = directory / 'alias.bin'
        alias.symlink_to(original)
        mpi(original, 3, '--csv', alias, success=False)
        same = directory / 'mesmo.csv'
        mpi(original, 3, '--csv', same, '--distancias', same, success=False)
        mpi(original, 3, '--csv', same, '--distancias', str(directory) + '/./mesmo.csv', success=False)
        linked_directory = directory / 'pasta-link'
        linked_directory.symlink_to(directory, target_is_directory=True)
        mpi(original, 3, '--csv', same, '--distancias', linked_directory / same.name, success=False)
        incompatible = directory / 'incompativel.csv'
        incompatible.write_text('cabecalho de outro programa\n')
        mpi(original, 3, '--csv', incompatible, success=False)
        assert incompatible.read_text() == 'cabecalho de outro programa\n'
        mpi(original, 3, '--distancias', directory / 'ausente' / 'distancias.csv', success=False)
        mpi(original, 3, '--csv', directory / 'ausente' / 'metricas.csv', success=False)
        assert original.read_bytes() == data
        total += 9
        print('OK: CSR malformado, argumentos, falhas de escrita e protecao dos arquivos', flush=True)

        metrics = directory / 'append.csv'
        for source in (0, 2):
            mpi(original, 2, source, '--csv', metrics, threads=2)
        with metrics.open(newline='') as stream:
            assert [int(row['fonte']) for row in csv.DictReader(stream)] == [0, 2]
        total += 2

        text = directory / 'snap.txt'
        text.write_text('# IDs esparsos, repeticoes e vertice isolado\n10 20\n10 20\n20 40\n90 90\n')
        for directed in (False, True):
            binary = directory / 'preprocessado.bin'
            execute([str(ROOT / 'datasets/preprocessador'), str(text), str(binary),
                     'dirigido' if directed else 'nao-dirigido'], threads=2)
            expected_graph = adjacency(4, [(0, 1), (1, 2)], directed)
            output = directory / 'pipeline.csv'
            mpi(binary, 5, '--validar', '--distancias', output, threads=4)
            assert read_distances(output) == distances(expected_graph, 0)
            total += 1
        print(f'OK: {total} execucoes MPI; todas as distancias e metricas conferidas.', flush=True)


if __name__ == '__main__':
    main()
