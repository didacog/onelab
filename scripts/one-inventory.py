#!/usr/bin/env python3
"""Generate private OneDeploy inventory and verify agreement with Terraform."""
import argparse
import pathlib
import yaml


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('template', type=pathlib.Path)
    parser.add_argument('output', type=pathlib.Path)
    parser.add_argument('username')
    parser.add_argument('jump')
    parser.add_argument('--infra', type=pathlib.Path)
    args = parser.parse_args()
    one = yaml.safe_load(args.template.read_text())
    variables = one['all']['vars']
    variables['ansible_user'] = args.username
    variables['ansible_ssh_common_args'] = f'-o ProxyJump={args.jump}'
    if args.infra:
        infra = yaml.safe_load(args.infra.read_text())
        children = infra['all']['children']
        if set(children) != {'frontend', 'kvm', 'storage', 'ops'}:
            raise SystemExit('Unexpected infrastructure inventory groups')
        for src, dst in [('frontend', 'frontend'), ('kvm', 'node')]:
            a = {k: v['ansible_host'] for k, v in children[src]['hosts'].items()}
            b = {k: v['ansible_host'] for k, v in one[dst]['hosts'].items()}
            if a != b:
                raise SystemExit(f'OneDeploy inventory drift: {dst}')
        for key in ('ansible_user', 'ansible_ssh_common_args', 'ansible_python_interpreter'):
            if infra['all']['vars'][key] != variables[key]:
                raise SystemExit(f'OneDeploy inventory drift: {key}')
    tmp = args.output.with_suffix('.tmp')
    tmp.write_text(yaml.safe_dump(one, sort_keys=False))
    tmp.chmod(0o600)
    tmp.replace(args.output)


if __name__ == '__main__':
    main()
