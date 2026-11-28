#define main main_sequencial_original
#include "../src/sequencial.c"
#undef main

int main(int argc, char **argv)
{

    if (argc != 2) {

        return EXIT_FAILURE;

    }

    FILE *arquivo = fopen(argv[1], "rb");
    Cabecalho h;

    if (!arquivo || !checarArquivo(arquivo, &h)) {

        return EXIT_FAILURE;

    }

    int64_t *offsets = calloc((size_t)h.num_vertices + 1, sizeof *offsets);
    int32_t *vizinhos = calloc((size_t)h.num_arcos + 1, sizeof *vizinhos);
    int32_t *distancias = malloc((size_t)h.num_vertices * sizeof *distancias);
    int32_t *fila = malloc((size_t)h.num_vertices * sizeof *fila);

    if (!offsets || !vizinhos || !distancias || !fila ||
        fread(offsets, sizeof *offsets, (size_t)h.num_vertices + 1, arquivo) != (size_t)h.num_vertices + 1 ||
        fread(vizinhos, sizeof *vizinhos, (size_t)h.num_arcos, arquivo) != (size_t)h.num_arcos) {

        return EXIT_FAILURE;

    }

    fclose(arquivo);

    for (int64_t v = 0; v < h.num_vertices; v++) {

        distancias[v] = -1;

    }

    int32_t alcancados;
    processarGrafoSequencial(offsets, vizinhos, distancias, fila, &alcancados);

    for (int64_t v = 0; v < h.num_vertices; v++) {

        printf("%d\n", distancias[v]);

    }

    free(offsets);
    free(vizinhos);
    free(distancias);
    free(fila);
    return EXIT_SUCCESS;

}
