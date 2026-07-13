/*
 * Baked-in ASan defaults for the FUZZ build of kgt (linked in by mayhem/build.sh).
 *
 * kgt is an allocate-and-exit batch converter: it builds ASTs/railroad structures and
 * exits without freeing them, so LeakSanitizer reports "leaks" on every successful run.
 * detect_leaks=0 is baked into the binary (Mayhem's runtime ASAN_OPTIONS does not
 * override __asan_default_options); all other ASan/UBSan checks stay ON and HALTING.
 */
const char *__asan_default_options(void);

const char *
__asan_default_options(void)
{
	return "detect_leaks=0";
}
