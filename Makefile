.DEFAULT_GOAL := all

CC = gcc
CFLAGS ?= -O2 -std=c11 -Wall -Wextra -Wpedantic
OMPFLAGS ?= -fopenmp

all: sequencial

outputs:
	mkdir -p outputs

sequencial: outputs/sequencial

outputs/sequencial: src/sequencial.c | outputs
	$(CC) $(CFLAGS) $< -o $@

preprocess: compilar roadnet livejournal

compilar: datasets/preprocessador

datasets/preprocessador: datasets/preprocessador.c
	$(CC) $(CFLAGS) $(OMPFLAGS) $< -o $@

roadnet: compilar
	./datasets/preprocessador datasets/roadNet-CA.txt/roadNet-CA.txt datasets/roadNet-CA.csr.bin

livejournal: compilar
	./datasets/preprocessador datasets/soc-LiveJournal1.txt/soc-LiveJournal1.txt datasets/soc-LiveJournal1.csr.bin
	./datasets/preprocessador datasets/soc-LiveJournal1.txt/soc-LiveJournal1.txt datasets/soc-LiveJournal1-dirigido.csr.bin dirigido

orkut: compilar
	./datasets/preprocessador datasets/com-orkut.ungraph.txt/com-orkut.ungraph.txt datasets/com-orkut.ungraph.csr.bin

.PHONY: all sequencial preprocess compilar roadnet livejournal orkut \
	sequencial-roadnet sequencial-livejournal sequencial-livejournal-dir sequencial-orkut

sequencial-roadnet: sequencial
	./outputs/sequencial datasets/roadNet-CA.csr.bin

sequencial-livejournal: sequencial
	./outputs/sequencial datasets/soc-LiveJournal1.csr.bin

sequencial-livejournal-dir: sequencial
	./outputs/sequencial datasets/soc-LiveJournal1-dirigido.csr.bin

sequencial-orkut: sequencial
	./outputs/sequencial datasets/com-orkut.ungraph.csr.bin
