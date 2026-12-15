/* Build helper: turns files into C arrays. usage: embed NAME FILE [NAME FILE ...] */
#include <stdio.h>

int main(int argc, char **argv)
{
    for (int i = 1; i + 1 < argc; i += 2) {
        FILE *f = fopen(argv[i + 1], "rb");
        if (!f) {
            perror(argv[i + 1]);
            return 1;
        }
        printf("static const unsigned char %s[] = {", argv[i]);
        int c;
        for (long n = 0; (c = fgetc(f)) != EOF; n++)
            printf("%s%d,", n % 24 ? "" : "\n", c);
        puts("\n};");
        fclose(f);
    }
    return 0;
}
