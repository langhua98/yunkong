"""让 tests 能 import receiver/ 下的模块。"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
RECV = os.path.join(os.path.dirname(HERE), "receiver")
if RECV not in sys.path:
    sys.path.insert(0, RECV)
