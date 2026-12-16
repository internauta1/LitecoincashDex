"""Offline Windows updater tests. Only synthetic packages and test processes."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess as sp
import tempfile
import unittest
import zipfile

HERE = Path(__file__).resolve().parent
APP = 'litecoincashdexnext.exe'
HELPER = 'LccUpdate.exe'
KDFS = ['mm2_lccnext_8762.exe', 'kdf_lccnext_6133.exe']
REFERENCES = ['/r:System.' + n + '.dll' for n in
              ('IO.Compression', 'Runtime.Serialization', 'Windows.Forms')]
HARNESS = r"""
using System;
using System.IO;
class Exercise {
    static int Main(string[] args) {
        try {
            if(args[0]=="extract")
                PortableInstaller.Extract(args[1],args[2],args[3]);
            if(args[0]=="verify") {
                Console.WriteLine(PortableInstaller.Verify(args[1]));
            }
            if(args[0]=="replace") {
                bool started=PortableInstaller.Replace(args[1],args[2],dir=>args[3]=="ok");
                if(started!=(args[3]=="ok")) return 5;
            }
            return 0;
        } catch(Exception e) {
            Console.Error.WriteLine(e);
            return 1;
        }
    }
}
"""
# No wallet, network, UI or actual engine is present in the fixture.
PARENT = r"""
using System;
using System.Diagnostics;
using System.IO;
[assembly:System.Reflection.AssemblyVersion("0.1.VERSION.0")]
class Fixture {
    static int Main(string[] args) {
        if(args.Length==0) return 8;
        var info = new ProcessStartInfo(Path.Combine(args[0],"LccUpdate.exe"),
            Process.GetCurrentProcess().Id+" 0.1.11 "+args[1]){
            WorkingDirectory=args[0],UseShellExecute=false,CreateNoWindow=true,
            RedirectStandardInput=true,RedirectStandardOutput=true
        };
        using(var p=Process.Start(info)) {
            var status=p.StandardOutput.ReadLine();
            Console.WriteLine(status);
            if(status!="READY") return 7;
            p.StandardInput.Close();
            return p.WaitForExit(5000) && p.ExitCode==2 ? 0 : 6;
        }
    }
}
"""


def digest(data):
    return hashlib.sha256(data).hexdigest()


def run(args, ok=True):
    completed = sp.run(args, capture_output=True, timeout=40,
                       creationflags=sp.CREATE_NO_WINDOW)
    if (completed.returncode == 0) != ok:
        raise AssertionError((completed.returncode, completed.stdout, completed.stderr))
    return completed.stdout.strip()


@unittest.skipUnless(os.name == 'nt', 'Windows only')
class PortableTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temp = tempfile.TemporaryDirectory(prefix='lcc-compiler-')
        cls.addClassCleanup(temp.cleanup)
        cls.bin = Path(temp.name)
        compiler = Path(os.environ['SystemRoot']) / 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
        common = [compiler, '/nologo', '/platform:x64', '/optimize+', '/warnaserror+']
        src = HERE / 'PortableInstaller.cs'
        cls.exercise = cls.bin / 'exercise.exe'
        (cls.bin / 'exercise.cs').write_text(HARNESS)
        run(common + REFERENCES + ['/main:Exercise', '/out:'+str(cls.exercise),
                                   src, cls.bin/'exercise.cs'])
        run(common + REFERENCES + ['/target:winexe', '/out:'+str(cls.bin/HELPER), src])
        for version in ('10', '11'):
            fixture = cls.bin / 'fixture.cs'
            fixture.write_text(PARENT.replace('VERSION',version))
            run(common + ['/out:'+str(cls.bin/(version+'.exe')), fixture])

    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix='LCC test ')
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.old = self.root / 'original'
        self.stage = self.root / '.lcc-update-test'
        self.stage.mkdir()
        self.new = self.stage / 'next'
        self.zip = self.stage / 'package.zip'

    def package(self, path, version):
        path.mkdir()
        fk = {k: b'inert' for k in KDFS}
        data = {
            'BUILD_INFO.json':json.dumps(dict(mode='Production', signed=False,
                networks=[8762,6133], ports=[17883,17884],sourceCommit='a'*40,
                kdfSha256={k:digest(v).upper() for k,v in fk.items()})).encode(),
            APP:(self.bin/(version+'.exe')).read_bytes(),
            HELPER:(self.bin/HELPER).read_bytes(),
            'data/app.so':b'placeholder',
            'flutter_windows.dll':b'stub',
            **fk,
        }
        data['HASHES.json']=json.dumps([{'path':n,'sha256':digest(v).upper()}
                                       for n,v in data.items()]).encode()
        for name, value in data.items():
            (path/name).parent.mkdir(exist_ok=True,parents=True)
            (path/name).write_bytes(value)
        return data

    def test_extract_and_verify(self):
        entries=self.package(self.old,'11')
        with zipfile.ZipFile(self.zip,'w',zipfile.ZIP_DEFLATED) as z:
            for n,v in entries.items():
                z.writestr(n,v)
        run([self.exercise,'extract',self.zip,'0'*64,self.new],ok=False)
        self.assertFalse(self.new.exists())
        run([self.exercise,'extract',self.zip,digest(self.zip.read_bytes()),self.new])
        self.assertEqual(run([self.exercise,'verify',self.new]),b'0.1.11')
        (self.new/'data/app.so').write_bytes(b'changed')
        run([self.exercise,'verify',self.new],ok=False)

    def test_refuse_unsafe_member_or_duplicate(self):
        for name in ['../bad', 'outside\\file', 'C:/x', 'bad:file','a/CON', 'test.','TEST']:
            with self.subTest(name=name):
                with zipfile.ZipFile(self.zip,'w') as z:
                    z.writestr('test',b'x')
                    z.writestr(name,b'x')
                # Windows normalises backslashes when writing a ZIP. Keep
                # the adversarial name in the local and central headers.
                if '\\' in name:
                    self.zip.write_bytes(self.zip.read_bytes().replace(b'outside/file',b'outside\\file'))
                target=self.stage/('candidate-'+str(len(list(self.stage.iterdir()))))
                run([self.exercise,'extract',self.zip,digest(self.zip.read_bytes()),target],ok=False)
                self.assertFalse(target.exists())

    def test_untracked_data_stays_put(self):
        self.package(self.old,'10')
        (self.old/'private.txt').write_bytes(b'keep')
        run([self.exercise,'verify',self.old],ok=False)
        self.assertEqual((self.old/'private.txt').read_bytes(),b'keep')

    def test_real_worker_cancellation(self):
        self.package(self.old,'10')
        entries=self.package(self.root/'fixture','11')
        shutil.copyfile(self.bin/HELPER,self.stage/HELPER)
        with zipfile.ZipFile(self.zip,'w') as z:
            for n,v in entries.items():
                z.writestr(n,v)
        self.assertEqual(run([self.old/APP,self.stage,digest(self.zip.read_bytes())]),b'READY')
        self.assertFalse((self.stage/'previous').exists())
        self.assertEqual(run([self.exercise,'verify',self.old]),b'0.1.10')

    def test_install_retains_backup(self):
        self.package(self.old,'10')
        self.package(self.new,'11')
        run([self.exercise,'replace',self.old,self.stage,'ok'])
        self.assertEqual(run([self.exercise,'verify',self.old]),b'0.1.11')
        self.assertEqual(run([self.exercise,'verify',self.stage/'previous']),b'0.1.10')

    def test_failed_launch_restores_original(self):
        self.package(self.old,'10')
        self.package(self.new,'11')
        run([self.exercise,'replace',self.old,self.stage,'crash'])
        self.assertEqual(run([self.exercise,'verify',self.old]),b'0.1.10')
        self.assertEqual(run([self.exercise,'verify',self.stage/'failed']),b'0.1.11')

    def test_missing_candidate_restores_original(self):
        self.package(self.old,'10')
        run([self.exercise,'replace',self.old,self.stage,'ok'],ok=False)
        self.assertEqual(run([self.exercise,'verify',self.old]),b'0.1.10')
