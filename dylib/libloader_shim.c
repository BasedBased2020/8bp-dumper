// Clean replacement for the third-party Frameworks/libloader.framework/libloader.
//
// The 56.36.1 main executable binds exactly one symbol, _b0, from the original
// libloader (__got slot 0x10440fa30; one bound fixup). The earlier library built
// that export as a no-op returning its first argument unchanged. The replacement
// keeps that same ABI without the original library's constructors or network code.
//
// The main executable itself is not patched: its existing libloader dependency
// simply resolves to this small library instead.

#include <stdint.h>

__attribute__((visibility("default"), used))
void *b0(void *value, void *unused1, void *unused2, void *unused3) {
    (void)unused1;
    (void)unused2;
    (void)unused3;
    return value;
}
