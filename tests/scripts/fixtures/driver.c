/* A stand-in driver library. Its initializer makes the dynamic linker trace "calling init". */
static void __attribute__((constructor))
initialize(void)
{
}
