"""Reject accidental runtime data and private deployment defaults before distribution."""
from pathlib import Path, PurePosixPath
import re
import stat
import subprocess
import sys
import zipfile

PRIVATE_NAMES = {
    'auth.json', 'codex-hosts.json', 'identity.json', 'pair.json', 'pair.png',
    'routes.json', 'state.json', 'push.json', 'relay-target', 'id_ed25519', 'id_rsa', '.netrc',
}
PRIVATE_SUFFIXES = {
    '.key', '.pem', '.p8', '.p12', '.pfx', '.keychain-db', '.mobileprovision',
    '.provisionprofile', '.ipa', '.log', '.sqlite', '.sqlite-shm', '.sqlite-wal',
    '.tar', '.gz', '.zip',
}
SECRETS = re.compile(
    rb'-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----|'
    rb'(?:gh[pousr]_|sk-)[A-Za-z0-9_-]{25,}|'
    rb'"(?:pin|token)"\s*:\s*"[0-9a-fA-F]{64}"'
)
ENDPOINT = re.compile(rb'wss://([a-z0-9.-]+\.[a-z0-9-]+)/v1/tunnel', re.I)


def check(name, data):
    path = PurePosixPath(name.lower())
    if (path.is_absolute() or set(path.parts) & {'..', '.git', '.local', '.ssh', 'xcuserdata'}
            or path.name in PRIVATE_NAMES or path.suffix in PRIVATE_SUFFIXES
            or (path.name.startswith('.env') and path.name != '.env.example')):
        raise SystemExit(f'禁止分发本机数据或嵌套归档 {name}')
    if SECRETS.search(data):
        raise SystemExit(f'可能含有私钥或凭据 {name}')
    for host in ENDPOINT.findall(data):
        if not host.lower().endswith((b'.example.com', b'.example.org', b'.example.net')):
            raise SystemExit(f'请移除真实中继地址 {name}')
    if re.search(rb'\$\{(?:DEPLOY_HOST|RELAY_IP):-[a-zA-Z0-9]', data):
        raise SystemExit(f'禁止内置远程部署目标 {name}')


def main(archives):
    if not archives:
        files = subprocess.check_output(['git', 'ls-files', '-z']).split(b'\0')
        for name in filter(None, files):
            path = Path(name.decode())
            if path.is_symlink():
                raise SystemExit(f'不能分发符号链接 {path}')
            check(str(path), path.read_bytes())
    for archive in archives:
        with zipfile.ZipFile(archive) as z:
            for entry in z.infolist():
                if stat.S_ISLNK(entry.external_attr >> 16):
                    raise SystemExit(f'归档含符号链接 {entry.filename}')
                if not entry.is_dir():
                    check(entry.filename, z.read(entry))
    print('分发文件、凭据特征与中继默认值检查通过')


if __name__ == '__main__':
    main(sys.argv[1:])
