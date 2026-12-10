/* Lexra RLX5281 + Realtek 2.6.30 kernel: rdhwr $29 is not emulated (SIGSEGV).
 * Keep the thread pointer in a variable set by __set_thread_area.
 * Valid only for single-threaded programs: pthread_create'd threads would see the main thread's tp. */
extern uintptr_t __mips_soft_tp __attribute__((__visibility__("hidden")));
static inline uintptr_t __get_tp()
{
	return __mips_soft_tp;
}

#define TLS_ABOVE_TP
#define GAP_ABOVE_TP 0

#define TP_OFFSET 0x7000
#define DTP_OFFSET 0x8000

#define MC_PC pc
