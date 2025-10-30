Here is a basic example of how to use aPLib in C to compress a file:

```c
#include <stdio.h>
#include <stdlib.h>
#include "aplib.h"

int main(int argc, char *argv[]) {
    FILE *source_file, *dest_file;
    unsigned char *source_data, *packed_data, *work_mem;
    unsigned int source_size, packed_size;

    if (argc < 3) {
        printf("Usage: %s <source_file> <destination_file>\n", argv[0]);
        return 1;
    }

    // Open files
    source_file = fopen(argv[1], "rb");
    dest_file = fopen(argv[2], "wb");

    // Get source file size
    fseek(source_file, 0, SEEK_END);
    source_size = ftell(source_file);
    fseek(source_file, 0, SEEK_SET);

    // Allocate memory
    source_data = (unsigned char *) malloc(source_size);
    packed_data = (unsigned char *) malloc(aP_max_packed_size(source_size));
    work_mem = (unsigned char *) malloc(aP_workmem_size(source_size));

    // Read source data
    fread(source_data, 1, source_size, source_file);

    // Compress data
    packed_size = aP_pack(source_data, packed_data, source_size, work_mem, NULL, NULL);

    // Write compressed data
    fwrite(packed_data, 1, packed_size, dest_file);

    // Clean up
    free(source_data);
    free(packed_data);
    free(work_mem);
    fclose(source_file);
    fclose(dest_file);

    return 0;
}
```

