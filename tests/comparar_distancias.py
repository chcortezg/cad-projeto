#!/usr/bin/env python3
import csv
import itertools
import struct
import sys


def main():
    if len(sys.argv) != 4:
        raise SystemExit('uso: comparar_distancias.py <grafo.csr.bin> <referencia.txt> <distancias.csv>')
    with open(sys.argv[1], 'rb') as arquivo:
        magic, versao, flags, n, m = struct.unpack('=8sIIqq', arquivo.read(32))
    if magic != b'BFSCSR1\0' or versao != 1 or n <= 0:
        raise SystemExit('cabecalho CSR invalido')
    quantidade = 0
    with open(sys.argv[2]) as referencia, open(sys.argv[3], newline='') as resultado:
        leitor = csv.DictReader(resultado)
        if leitor.fieldnames != ['vertice', 'distancia']:
            raise SystemExit('cabecalho de distancias invalido')
        for vertice, par in enumerate(itertools.zip_longest(referencia, leitor)):
            linha, registro = par
            if linha is None or registro is None:
                raise SystemExit('quantidades diferentes de distancias')
            if int(registro['vertice']) != vertice or int(registro['distancia']) != int(linha):
                raise SystemExit('distancia divergente no vertice {}'.format(vertice))
            quantidade += 1
    if quantidade != n:
        raise SystemExit('quantidade de distancias diferente de n')
    print('comparacao com sequencial da equipe: OK ({} distancias)'.format(quantidade), flush=True)


if __name__ == '__main__':
    main()
