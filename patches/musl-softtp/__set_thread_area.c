#include "pthread_impl.h"

uintptr_t __mips_soft_tp __attribute__((__visibility__("hidden")));

int __set_thread_area(void *p)
{
	__mips_soft_tp = (uintptr_t)p;
	return __syscall(SYS_set_thread_area, p);
}
