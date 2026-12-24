"""Compiles the PC program's chrome with the compiler that ships with Windows: python tools/make_shader.py"""
import ctypes, pathlib, sys

APP = pathlib.Path(__file__).resolve().parent.parent / "receiver/Receiver.App"
source = (APP / "Chrome.fx").read_bytes()
compiler = ctypes.WinDLL("d3dcompiler_47")
code, errors = ctypes.c_void_p(), ctypes.c_void_p()


def read(blob):
    table = ctypes.cast(ctypes.cast(blob, ctypes.POINTER(ctypes.c_void_p))[0], ctypes.POINTER(ctypes.c_void_p))
    data = ctypes.WINFUNCTYPE(ctypes.c_void_p, ctypes.c_void_p)(table[3])(blob)
    size = ctypes.WINFUNCTYPE(ctypes.c_size_t, ctypes.c_void_p)(table[4])(blob)
    return ctypes.string_at(data, size)


result = compiler.D3DCompile(source, ctypes.c_size_t(len(source)), b"Chrome.fx", None, None, b"main", b"ps_3_0",
                             1 << 15, 0, ctypes.byref(code), ctypes.byref(errors))
if errors.value:
    print(read(errors).decode(errors="replace"))
if result:
    sys.exit(1)
(APP / "Chrome.ps").write_bytes(read(code))
print("Chrome.ps", (APP / "Chrome.ps").stat().st_size, "bytes")
