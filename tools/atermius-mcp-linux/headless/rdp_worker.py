# Embedded in the CLI. Isolate FreeRDP's native event loop in a child.
# No shell, X11, clipboard, filesystem redirection or network listener.
import ctypes as c
import json
import os
import select
import struct
import sys
import time

out = os.fdopen(3, 'wb', buffering=0)
ptr, text, u32 = c.c_void_p, c.c_char_p, c.c_uint32
lib = c.CDLL(sys.argv[1])

def bind(name, result, *args):
    fn = getattr(lib, 'aterm_rdp_' + name)
    fn.argtypes = args
    fn.restype = result
    return fn

create = bind('create_ex', ptr, text, c.c_int, text, text, text, text)
connect = bind('connect', c.c_int, ptr)
rejected = bind('rejected_certificate', c.c_int, ptr, text, u32)
error = bind('error', u32, ptr)
poll = bind('poll', c.c_int, ptr)
frame = bind('frame', ptr, ptr, c.POINTER(u32))
key = bind('key', c.c_int, ptr, u32, c.c_int, c.c_int)
mouse = bind('mouse', c.c_int, ptr, c.c_int, c.c_int, u32)
free = bind('free', None, ptr)

def send(data):
    data = memoryview(data)
    while data:
        data = data[out.write(data):]

def reply(**data):
    send(json.dumps(data).encode() + b'\n')

def run():
    params = json.loads(sys.stdin.buffer.readline())
    config = b'version=1\naudio=2\nclipboard=0\nclipboard_files=0\n'
    handle = create(params['host'].encode(), params['port'], params['user'].encode(),
                    params['password'].encode(), params['pin'].encode(), config)
    probe = params.get('probe')
    del params
    if not handle:
        reply(error='RDP engine rejected connection settings')
        return
    try:
        if probe:
            reply()
            return
        if not connect(handle):
            pin = c.create_string_buffer(65)
            if rejected(handle, pin, 65):
                reply(error='RDP certificate requires verification', fingerprint=pin.value.decode())
            else:
                reply(error='RDP connection failed (FreeRDP %08x)' % error(handle))
            return
        reply()
        info = (u32 * 4)()
        while poll(handle):
            if not select.select([sys.stdin.buffer], [], [], 0.005)[0]:
                continue
            line = sys.stdin.buffer.readline()
            if not line:
                break
            request = json.loads(line)
            kind = request['kind']
            if request.get('expected_width'):
                frame(handle, info)
                if (info[0], info[1]) != (request['expected_width'], request['expected_height']):
                    reply(error='RDP desktop size changed')
                    continue
            if kind == 'revision':
                frame(handle, info)
                reply(width=info[0], height=info[1], revision=info[3])
            elif kind == 'frame':
                pixels = frame(handle, info)
                deadline = time.monotonic() + 4
                while (not pixels or not info[3]) and time.monotonic() < deadline:
                    if not poll(handle):
                        return
                    time.sleep(0.005)
                    pixels = frame(handle, info)
                w, h, stride, revision = info
                if (not pixels or not revision or not 0 < w <= 8192 or not 0 < h <= 8192
                        or w*h > 16777216 or not 4*w <= stride <= 65536):
                    reply(error='RDP desktop has no usable frame yet')
                    continue
                reply(width=w, height=h, revision=revision)
                for row in range(h):
                    send(c.string_at(pixels + row*stride, 4*w))
            elif kind == 'pointer':
                frame(handle, info)
                x, y = request['x'], request['y']
                ok = 0 <= x < info[0] and 0 <= y < info[1] and mouse(handle, x, y, request['buttons'])
                reply(error='' if ok else 'RDP pointer input rejected')
            elif kind == 'key':
                ok = key(handle, request['key'], request['down'], request['unicode'])
                reply(error='' if ok else 'RDP key input rejected')
            else:
                break
    finally:
        free(handle)

run()
