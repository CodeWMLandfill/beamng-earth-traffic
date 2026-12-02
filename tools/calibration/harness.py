# Offline macro-model experiments in LuaJIT (lupa), using the mod's own Lua modules.
import os, sys, json
from lupa import luajit21 as L
ROOT=os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
def rt():
    lua=L.LuaRuntime(unpack_returned_tuples=True)
    ext=ROOT+'/mod/lua/ge/extensions'; tests=ROOT+'/tests/lua'
    lua.execute(f"package.path='{ext}/?.lua;{tests}/?.lua;'..package.path")
    lua.execute(f"HW_ROOT='{ROOT}'"); lua.execute("require('stub')")
    lua.execute(open(os.path.dirname(os.path.abspath(__file__))+'/harness.lua').read())
    return lua
