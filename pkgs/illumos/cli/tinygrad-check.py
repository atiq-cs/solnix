"""tinygrad's in-build check (py-tg1.nix): a vector add on DEV=PYTHON and the CARD_INFO argument size."""

import ctypes

import tinygrad.runtime.autogen.nv_615 as nv
from tinygrad import Tensor

added = (Tensor([1.0, 2.0, 3.0]) + Tensor([10.0, 20.0, 30.0])).tolist()
print(added, ctypes.sizeof(nv.nv_ioctl_card_info_t) * 64)
