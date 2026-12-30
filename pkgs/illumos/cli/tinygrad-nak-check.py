"""tinygrad's NAK check (py-tg1.nix): render a vector add and a 16x16 matmul for sm_86 and compile both with NAK.

It runs on a host with no GPU.  The kernels are scheduled on DEV=PYTHON, rendered to NIR by NAKRenderer, and compiled
by tinymesa's nak_compile_shader.  The output is one line, and every result reads PASS when the binary carries a
nak_shader_info header for sm_86 and machine code after it.
"""

import ctypes

from tinygrad import Tensor
from tinygrad.codegen import to_program
from tinygrad.helpers import Target
from tinygrad.renderer.nir import NAKRenderer
from tinygrad.runtime.autogen import mesa
from tinygrad.uop.ops import Ops


def compile_for_sm86(name, out):
    """Compile the last kernel of the schedule that realizes `out`, and describe the NAK binary as `name`."""
    linear = out.schedule_linear()
    sinks = [call for call in linear.src if call.src[0].op == Ops.SINK]
    renderer = NAKRenderer(Target("NV", arch="sm_86"))
    prg = to_program(sinks[-1].src[0], renderer)
    lib = renderer.compiler.compile(prg.src[2].arg)
    info = mesa.struct_nak_shader_info.from_buffer_copy(lib)
    code = len(lib) - ctypes.sizeof(info)
    ok = info.sm == 86 and info.num_gprs > 0 and code > 0
    return f"{'PASS' if ok else 'FAIL'} {name} sm_{info.sm} gprs={info.num_gprs} code={code}"


results = []
for name, build in (
    ("add", lambda: Tensor.arange(1024).float().realize() + Tensor.ones(1024).realize()),
    ("matmul", lambda: Tensor.ones(16, 16).contiguous().realize() @ Tensor.ones(16, 16).contiguous().realize()),
):
    results.append(compile_for_sm86(name, build()))
print(" ".join(results) + " ", flush=True)
