#!/usr/bin/env python3
"""Offline controller tests; external infrastructure commands are simulated."""
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest
import yaml

ROOT = pathlib.Path(__file__).resolve().parents[1]
# Nonsecret test value; no real user credentials are used.
PASSWORD = 'mock-only!$# test'
MOCK = r'''
import json, os, pathlib, sys
name = pathlib.Path(sys.argv[0]).name
args = sys.argv[1:]
root = pathlib.Path(os.environ['TEST_ROOT'])
secret = os.environ.get('ONEADMIN_PASSWORD')
expected = os.environ.get('TEST_PASSWORD')
assert not any(expected and expected in a for a in args), 'credential in argv'
with (root/'calls').open('a') as f:
    f.write(json.dumps([name,args,secret is not None])+'\n')
if name == 'python':
    if args[:2] and args[0]=='-c' and args[1].startswith('import ansible.release;'):
        sys.exit(0)
    os.execv(os.environ['TEST_PYTHON'], [os.environ['TEST_PYTHON'], *args])
if name == 'terraform':
    assert secret is None, 'credential in Terraform environment'
    args = args[1:]
    if args[:2] == ['workspace','show']: print('default')
    elif args[:2] == ['state','list']:
        print(os.environ.get('TEST_STATE_LIST',''))
    elif args[:2] == ['show','-json']:
        if len(args)==2:
            print(os.environ.get('TEST_STATE_JSON','{}'))
        else:
            values = {k[7:]:{'value':v} for k,v in os.environ.items() if k.startswith('TF_VAR_')}
            values['pool_name']={'value':'onelab'}
            if 'pci_host_devices' in values: values['pci_host_devices']['value']=json.loads(values['pci_host_devices']['value'])
            if os.environ.get('TEST_PLAN_BAD_TARGET'): values['libvirt_uri']['value']='wrong'
            actions = json.loads(os.environ.get('TEST_PLAN_ACTIONS','[]'))
            print(json.dumps({'variables':values,'resource_changes':actions}))
    elif args[:1] == ['plan']:
        for a in args:
            if a.startswith('-out='): pathlib.Path(a[5:]).touch()
    elif args[:1] == ['output']:
        if args[-1]=='nodes': print(json.dumps({'one-fe01':{'interfaces':[{'key':'mgmt','addresses':['10.150.0.10/24']}]}}))
        elif args[-1]=='ansible_inventory': print((root/'fixture.yml').read_text())
    elif args[:1] not in (['validate'],['apply']): sys.exit('unexpected terraform args')
elif name == 'virsh':
    assert secret is None, 'credential in virsh environment'
    assert args[:2]==['-c',os.environ['TEST_VIR_URI']], args
    cmd=args[2]
    if cmd=='list' and '--name' in args: print(os.environ.get('TEST_DOMAINS',''))
    elif cmd=='domuuid': print(os.environ.get('TEST_DOMAIN_UUID','wrong-uuid'))
    elif cmd=='qemu-agent-command':
        import base64
        request=json.loads(args[-1])
        if request['execute']=='guest-exec': result={'pid':1}
        else: result={'exited':True,'exitcode':0,'out-data':base64.b64encode(b'ssh-ed25519 YWJj test').decode()}
        print(json.dumps({'return':result}))
elif name in ('ssh','ssh-keygen','scp'):
    assert secret is None, 'credential in ssh environment'
    if name == 'ssh' and any('mktemp /tmp/onelab-gpu.' in a for a in args):
        print('/tmp/onelab-gpu.ABC123xy')
    if name == 'ssh' and '/usr/local/sbin/onelab-gpu' in args and 'vfio' in args and os.environ.get('TEST_GPU_FAIL'):
        sys.exit(1)
elif name in ('ansible-playbook','ansible'):
    if 'opennebula.deploy.main' in args and '--syntax-check' not in args:
        assert secret == expected, 'wrong or missing OneDeploy credential'
        assert 'ansible.builtin.env' in args[-1], 'missing env lookup'
    else: assert secret is None, 'credential in unrelated Ansible command'
elif name == 'ansible-vault':
    assert secret is None
    if args[0]=='view': print(json.dumps({'one_pass':expected}))
    else: sys.exit('unsupported mock Vault command')
else: sys.exit('unexpected mock executable')
'''


class Portability(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = pathlib.Path(self.temp.name)
        for name in ('scripts','terraform','ansible'):
            shutil.copytree(ROOT/name, self.root/name, ignore=shutil.ignore_patterns('.terraform','*.tfstate*','upstream','vault.yml','*.generated.yml','__pycache__'))
        (self.root/'.onelab').mkdir()
        upstream = self.root/'ansible/one-deploy/upstream/ansible_collections/opennebula/deploy/playbooks'
        upstream.mkdir(parents=True)
        (upstream/'main.yml').touch()
        mock = self.root/'mock'
        mock.write_text('#!'+sys.executable+'\n'+MOCK)
        mock.chmod(0o755)
        bin_dir = self.root/'.tools/bin'
        bin_dir.mkdir(parents=True)
        for cmd in ('terraform','virsh','ssh','ssh-keygen','scp'):
            (bin_dir/cmd).symlink_to(mock)
        for name in ('infrastructure','one-deploy'):
            envbin = self.root/'.venv'/name/'bin'
            envbin.mkdir(parents=True)
            for cmd in ('python','ansible-playbook','ansible','ansible-vault'):
                (envbin/cmd).symlink_to(mock)
        key = self.root/'id.pub'
        key.write_text('ssh-ed25519 YWJj test\n')
        (self.root/'.env').write_text(f'VMHOST=vmhost\nVMHOST_USER=labuser\nVM_USERNAME=ubuntu\nVM_SSH_PUBLIC_KEY_FILE="{key}"\n')
        self.env = {k:v for k,v in os.environ.items() if not k.startswith(('TF_','VMHOST','VM_USERNAME','VM_SSH','VM_PCI','ONEADMIN','ONELAB','ANSIBLE_','SUNSTONE_'))}
        self.env.update(TEST_ROOT=str(self.root), TEST_PYTHON=sys.executable,
                        TEST_PASSWORD=PASSWORD, TEST_VIR_URI='qemu+ssh://labuser@vmhost/system')
        self.fixture()

    def fixture(self):
        groups={name:{'hosts':{}} for name in ('frontend','kvm','storage','ops')}
        groups['frontend']['hosts']={'one-fe01':{'ansible_host':'10.150.0.10'}}
        groups['kvm']['hosts']={f'one-kvm0{i}':{'ansible_host':f'10.150.0.2{i}'} for i in (1,2)}
        (self.root/'fixture.yml').write_text(yaml.safe_dump({'all':{'children':groups,'vars':{'ansible_user':'ubuntu','ansible_ssh_common_args':'-o ProxyJump=labuser@vmhost','ansible_python_interpreter':'/usr/bin/python3'}}}))

    def run_wrapper(self, target, **overrides):
        result=subprocess.run(['bash','scripts/onelab.sh',target],cwd=self.root,
                              env={**self.env,**overrides},stdin=subprocess.DEVNULL,
                              capture_output=True,text=True,timeout=90)
        self.assertNotIn(PASSWORD,result.stdout+result.stderr)
        return result

    def calls(self):
        p=self.root/'calls'
        return [json.loads(line) for line in p.read_text().splitlines()] if p.exists() else []

    def assert_ok(self, result):
        self.assertEqual(result.returncode,0,result.stdout+result.stderr)

    def test_check_without_vault_or_password(self):
        self.assert_ok(self.run_wrapper('check'))
        self.assertFalse(any(c[0]=='ansible-vault' for c in self.calls()))
        inv=yaml.safe_load((self.root/'.onelab/one-deploy.generated.yml').read_text())
        self.assertEqual(inv['all']['vars']['ansible_user'],'ubuntu')
        self.assertEqual(inv['all']['vars']['ansible_ssh_common_args'],'-o ProxyJump=labuser@vmhost')
        self.assertNotIn('one_pass',inv['all']['vars'])

    def test_env_precedence(self):
        self.assert_ok(self.run_wrapper('check',VMHOST='other-host',VMHOST_USER='',VM_USERNAME='operator',TEST_VIR_URI='qemu+ssh://other-host/system'))
        inv=yaml.safe_load((self.root/'.onelab/one-deploy.generated.yml').read_text())
        self.assertEqual(inv['all']['vars']['ansible_user'],'operator')
        self.assertEqual(inv['all']['vars']['ansible_ssh_common_args'],'-o ProxyJump=other-host')

    def test_bad_config_and_overrides(self):
        for env in ({'VMHOST':'bad;host'},{'VMHOST_STORAGE_PATH':'/x/../y'},
                    {'SUNSTONE_LOCAL_PORT':'65536'},{'VM_USERNAME':'root'},
                    {'TF_VAR_networks':'{}'},{'TF_CLI_ARGS_plan':'-refresh=false'}):
            with self.subTest(env=env): self.assertNotEqual(self.run_wrapper('check',**env).returncode,0)
        self.assertFalse(self.calls())

    def test_plan_never_applies(self):
        self.assert_ok(self.run_wrapper('plan'))
        self.assertFalse(any(c[0]=='terraform' and 'apply' in c[1] for c in self.calls()))
        self.assertFalse((self.root/'.onelab/preview.tfplan').exists())

    def test_plan_rejects_bad_target_and_replacement(self):
        for env in ({'TEST_PLAN_BAD_TARGET':'1'}, {'TEST_PLAN_ACTIONS':json.dumps([{'address':'module.nodes["one-fe01"].libvirt_domain.vm','change':{'actions':['delete','create']}}])}):
            self.assertNotEqual(self.run_wrapper('plan',**env).returncode,0)
        self.assertFalse(any(c[0]=='terraform' and 'apply' in c[1] for c in self.calls()))

    def test_untracked_domain(self):
        r=self.run_wrapper('plan',TEST_DOMAINS='one-fe01')
        self.assertNotEqual(r.returncode,0)
        self.assertIn('Untracked existing domain',r.stderr)

    def test_domain_uuid_mismatch(self):
        (self.root/'terraform/infrastructure/terraform.tfstate').touch()
        addr='module.nodes["one-fe01"].libvirt_domain.vm'
        state={'values':{'root_module':{'child_modules':[{'resources':[{'address':addr,'values':{'uuid':'expected-uuid'}}]}]}}}
        r=self.run_wrapper('plan',TEST_DOMAINS='one-fe01',TEST_STATE_LIST=addr,TEST_STATE_JSON=json.dumps(state))
        self.assertNotEqual(r.returncode,0)
        self.assertIn('Domain UUID mismatch',r.stderr)

    def test_missing_noninteractive_credential(self):
        r=self.run_wrapper('deploy')
        self.assertNotEqual(r.returncode,0)
        self.assertIn('noninteractive deployment',r.stderr)
        self.assertFalse(any(c[0]=='terraform' and 'apply' in c[1] for c in self.calls()))

    def test_environment_credential_wins_over_vault(self):
        (self.root/'.onelab/vault.yml').write_text('not a valid vault')
        self.assert_ok(self.run_wrapper('deploy',ONEADMIN_PASSWORD=PASSWORD))
        self.assertFalse(any(c[0]=='ansible-vault' for c in self.calls()))
        self.assertTrue(any(c[0]=='ansible-playbook' and c[2] for c in self.calls()))

    def test_vault_password_file_mode(self):
        (self.root/'.onelab/vault.yml').write_text('$ANSIBLE_VAULT;1.1;AES256\nmock\n')
        password_file=self.root/'vault-password'
        password_file.write_text('mock-unlock')
        self.assert_ok(self.run_wrapper('deploy',ANSIBLE_VAULT_PASSWORD_FILE=str(password_file)))
        calls=[c for c in self.calls() if c[0]=='ansible-vault']
        self.assertEqual(len(calls),1)
        self.assertIn('--vault-password-file',calls[0][1])

    def test_gpu_configuration_rejected(self):
        for pci in ('bad', '{"one-fe01":["0000:01:00.0"]}',
                    '{"one-kvm01":["0000:01:00.0","0000:01:00.0"]}',
                    '{"one-kvm01":["0000:01:00.8"]}'):
            self.assertNotEqual(self.run_wrapper('plan',VM_PCI_HOST_DEVICES=pci).returncode,0)
        self.assertFalse(self.calls())

    def test_gpu_deploy_order_and_failure(self):
        pci=json.dumps({'one-kvm01':[f'0000:01:00.{i}' for i in range(4)]})
        self.assertNotEqual(self.run_wrapper('deploy',VM_PCI_HOST_DEVICES=pci,ONEADMIN_PASSWORD=PASSWORD,TEST_GPU_FAIL='1').returncode,0)
        calls=self.calls()
        self.assertFalse(any(c[0]=='terraform' and 'apply' in c[1] for c in calls))
        self.assertTrue(any(c[0]=='ssh' and 'vfio' in c[1] for c in calls))
        (self.root/'calls').unlink()
        self.assert_ok(self.run_wrapper('deploy',VM_PCI_HOST_DEVICES=pci,ONEADMIN_PASSWORD=PASSWORD))
        calls=self.calls()
        plan=next(i for i,c in enumerate(calls) if c[0]=='terraform' and 'plan' in c[1])
        install=next(i for i,c in enumerate(calls) if c[0]=='ssh' and 'install' in c[1])
        vfio=next(i for i,c in enumerate(calls) if c[0]=='ssh' and 'vfio' in c[1])
        apply=next(i for i,c in enumerate(calls) if c[0]=='terraform' and 'apply' in c[1])
        self.assertLess(plan,install)
        self.assertLess(install,vfio)
        self.assertLess(vfio,apply)

    def test_cpu_deploy_never_calls_gpu(self):
        self.assert_ok(self.run_wrapper('deploy',VM_PCI_HOST_DEVICES='{}',ONEADMIN_PASSWORD=PASSWORD))
        self.assertFalse(any(c[0]=='scp' or '/usr/local/sbin/onelab-gpu' in c[1] for c in self.calls()))

    def test_gpu_preview_never_calls_gpu(self):
        pci=json.dumps({'one-kvm01':[f'0000:01:00.{i}' for i in range(4)]})
        self.assert_ok(self.run_wrapper('plan',VM_PCI_HOST_DEVICES=pci))
        self.assertFalse(any(c[0]=='scp' or '/usr/local/sbin/onelab-gpu' in c[1] for c in self.calls()))

    def test_inventory_drift_rejected(self):
        inv=self.root/'fixture.yml'
        inv.write_text(inv.read_text().replace('10.150.0.10','10.150.0.99'))
        result=subprocess.run([sys.executable,str(ROOT/'scripts/one-inventory.py'),str(ROOT/'ansible/one-deploy/inventory.yml'),str(self.root/'generated.yml'),'ubuntu','labuser@vmhost','--infra',str(inv)],capture_output=True,text=True)
        self.assertNotEqual(result.returncode,0)
        self.assertIn('inventory drift',result.stderr)


if __name__ == '__main__':
    unittest.main(verbosity=2)
