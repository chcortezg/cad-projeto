preprocess: compilar roadnet livejournal

compilar:
	gcc -O2 -fopenmp datasets/preprocessador.c -o datasets/preprocessador

roadnet: compilar
	./datasets/preprocessador datasets/roadNet-CA.txt/roadNet-CA.txt datasets/roadNet-CA.csr.bin

livejournal: compilar
	./datasets/preprocessador datasets/soc-LiveJournal1.txt/soc-LiveJournal1.txt datasets/soc-LiveJournal1.csr.bin
	./datasets/preprocessador datasets/soc-LiveJournal1.txt/soc-LiveJournal1.txt datasets/soc-LiveJournal1-dirigido.csr.bin dirigido

orkut: compilar
	./datasets/preprocessador datasets/com-orkut.ungraph.txt/com-orkut.ungraph.txt datasets/com-orkut.ungraph.csr.bin

.PHONY: preprocess compilar roadnet livejournal

sequencial-roadnet:
	gcc -O2 -std=c11 ./src/sequencial.c -o ./outputs/sequencial
	./outputs/sequencial ../processador-dataset/datasets/roadNet-CA.csr.bin 0

sequencial-livejournal:
	gcc -std=c11 ./src/sequencial.c -o ./outputs/sequencial
	./outputs/sequencial ../processador-dataset/datasets/soc-LiveJournal1.csr.bin

sequencial-livejournal-dir:
	gcc -std=c11 ./src/sequencial.c -o ./outputs/sequencial
	./outputs/sequencial ../processador-dataset/datasets/soc-LiveJournal1.csr.bin

sequencial-orkut:
	gcc -std=c11 ./src/sequencial.c -o ./outputs/sequencial
	./outputs/sequencial ../processador-dataset/datasets/com-orkut.ungraph.csr.bin

MPICC ?= mpicc
MPI_CFLAGS ?= -O2 -std=c11 -Wall -Wextra -Wpedantic

outputs:
	mkdir -p outputs

mpi-openmp: outputs/mpi-openmp

outputs/mpi-openmp: src/paralelo-mpi-openmp.c | outputs
	$(MPICC) $(MPI_CFLAGS) -fopenmp $< -o $@

outputs/referencia-sequencial: tests/referencia_sequencial.c src/sequencial.c | outputs
	$(CC) $(MPI_CFLAGS) $< -o $@

test-mpi-openmp: mpi-openmp outputs/referencia-sequencial compilar
	python3 tests/test_mpi_openmp.py

test-mpi-openmp-stress: mpi-openmp outputs/referencia-sequencial
	python3 tests/test_mpi_openmp_stress.py

OPENMP_OFFLOAD_CC ?= gcc
OPENMP_OFFLOAD_FLAGS ?= -O3 -std=c11 -Wall -Wextra -Wpedantic -fopenmp

openmp-offload: outputs/bfs-openmp-gpu

outputs/bfs-openmp-gpu: src/openmp/bfs_openmp_gpu.c | outputs
	$(OPENMP_OFFLOAD_CC) $(OPENMP_OFFLOAD_FLAGS) $< -o $@

test-openmp-offload: openmp-offload
	BFS_OPENMP_PROGRAM=./outputs/bfs-openmp-gpu python3 tests/test_openmp_offload.py

.PHONY: mpi-openmp test-mpi-openmp test-mpi-openmp-stress openmp-offload test-openmp-offload
