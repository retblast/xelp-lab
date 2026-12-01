/* Exit without the dynamic linker, so the process writes no linker trace. x86-64 Linux only. */
void
_start(void)
{
	__asm__ volatile("mov $60, %eax\n\txor %edi, %edi\n\tsyscall");
}
