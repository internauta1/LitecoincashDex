"""Check a Windows release with the actual updater. Never start the wallet."""
import argparse
import hashlib
import os
from pathlib import Path
import re
import subprocess
import tempfile

CHECK = r"""
using System;
using System.IO;
class CheckPortable {
    static int Main(string[] args) {
        PortableInstaller.Extract(args[0],args[1],args[2]);
        var actual=PortableInstaller.Verify(args[2]);
        Console.WriteLine("Verified portable Windows package v"+actual);
        return actual.ToString()==args[3] ? 0 : 1;
    }
}
"""


def verify(archive, expected_hash):
    name = re.fullmatch(r'LitecoinCashDEXNext-v(\d+\.\d+\.\d+)-Windows-x64\.zip', archive.name)
    if not name or not re.fullmatch(r'[0-9a-fA-F]{64}', expected_hash):
        raise ValueError('Expected the Windows release filename and SHA-256')
    source = Path(__file__).with_name('PortableInstaller.cs')
    compiler = Path(os.environ['SystemRoot']) / 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
    with tempfile.TemporaryDirectory(prefix='lcc-verify-') as temp:
        root = Path(temp)
        entry = root / 'verify.cs'
        tool = root / 'verify.exe'
        folder = root / 'candidate'
        entry.write_text(CHECK, encoding='ascii')
        subprocess.run([compiler, '/nologo', '/platform:x64', '/optimize+', '/main:CheckPortable',
                        '/r:System.IO.Compression.dll', '/r:System.Runtime.Serialization.dll',
                        '/r:System.Windows.Forms.dll', '/out:'+str(tool), source, entry],
                       check=True, timeout=90)
        subprocess.run([tool, archive.resolve(), expected_hash, folder, name[1]], check=True, timeout=150)
        pin = hashlib.sha256((folder / 'LccUpdate.exe').read_bytes()).hexdigest().upper()
        if pin.encode('ascii') not in (folder / 'data/app.so').read_bytes():
            raise ValueError('The updater does not match the hash embedded in this app')
        print('Verified installer pin', pin)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('zip', type=Path)
    parser.add_argument('sha256')
    args = parser.parse_args()
    verify(args.zip, args.sha256)
