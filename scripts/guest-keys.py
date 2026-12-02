#!/usr/bin/env python3
"""Obtain guest SSH public keys through the trusted libvirt/QEMU guest agent."""
import base64
import concurrent.futures
import json
import pathlib
import subprocess
import sys
import time

URI = None

def agent(vm, command, arguments=None):
    request = {'execute': command}
    if arguments is not None:
        request['arguments'] = arguments
    result = subprocess.run(['virsh', '-c', URI, 'qemu-agent-command', vm,
                             '--timeout', '5', json.dumps(request)],
                            capture_output=True, text=True, timeout=15, check=True)
    return json.loads(result.stdout)['return']

def key_for(item):
    name, node = item
    ip = next(n['addresses'][0].split('/')[0] for n in node['interfaces'] if n['key'] == 'mgmt')
    deadline = time.monotonic() + 900
    last = 'waiting for guest agent'
    while time.monotonic() < deadline:
        try:
            pid = agent(name, 'guest-exec', {'path': '/usr/bin/cat',
                        'arg': ['/etc/ssh/ssh_host_ed25519_key.pub'],
                        'capture-output': True})['pid']
            for _ in range(10):
                result = agent(name, 'guest-exec-status', {'pid': pid})
                if result['exited']:
                    if result.get('exitcode') != 0:
                        raise ValueError('guest host key not ready')
                    parts = base64.b64decode(result['out-data'], validate=True).decode().split()
                    if len(parts) < 2 or parts[0] != 'ssh-ed25519':
                        raise ValueError('unexpected host key format')
                    base64.b64decode(parts[1], validate=True)
                    print(f'[OK] {name}: guest-agent SSH host key', file=sys.stderr)
                    return f'{ip},{name} {parts[0]} {parts[1]}\n'
                time.sleep(1)
        except (subprocess.SubprocessError, ValueError, KeyError) as error:
            last = str(error)
        time.sleep(5)
    raise RuntimeError(f'{name}: guest key unavailable: {last}')

def main():
    global URI
    if len(sys.argv) != 4:
        raise SystemExit("Usage: guest-keys.py LIBVIRT_URI NODES_JSON KNOWN_HOSTS")
    URI = sys.argv[1]
    nodes = json.loads(pathlib.Path(sys.argv[2]).read_text())
    if not nodes:
        raise SystemExit('No guests in Terraform output')
    out = pathlib.Path(sys.argv[3])
    with concurrent.futures.ThreadPoolExecutor(max_workers=5) as pool:
        keys = list(pool.map(key_for, sorted(nodes.items())))
    temporary = out.with_suffix('.tmp')
    temporary.write_text(''.join(keys))
    temporary.chmod(0o600)
    temporary.replace(out)

if __name__ == '__main__':
    main()
