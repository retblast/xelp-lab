/* Load each shared object named on the command line, as a driver loader does. */
#define _POSIX_C_SOURCE 200809L

#include <dlfcn.h>
#include <stdio.h>

int
main(int argc, char **argv)
{
	for (int i = 1; i < argc; ++i) {
		if (!dlopen(argv[i], RTLD_NOW | RTLD_LOCAL)) {
			fprintf(stderr, "%s\n", dlerror());
			return 1;
		}
	}
	return 0;
}
