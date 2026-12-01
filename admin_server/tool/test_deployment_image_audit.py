import copy, importlib.util, io, json, tarfile, tempfile, unittest
from pathlib import Path
spec = importlib.util.spec_from_file_location('image_audit', Path(__file__).with_name('deployment_image_audit.py'))
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

class ImageAuditTest(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory(prefix='hucares-image-unit-')
        self.root = Path(self.folder.name)
        self.config = [{'Os':'linux','Architecture':'amd64','Config':{'User':'65532:65532','Entrypoint':['/app/server'],'Env':['PORT=8080','DEPLOYMENT_CONTAINER=true']}}]
    def tearDown(self):
        self.folder.cleanup()
    def run_audit(self, extra=None, config=None):
        elf = bytearray(32); elf[:5] = b'\x7fELF\x02'; elf[18:20] = b'\x3e\x00'
        rows = {'app/server':bytes(elf),'etc/ssl/certs/ca-certificates.crt':b'public root CA'}
        rows.update(extra or {})
        layer = io.BytesIO()
        with tarfile.open(fileobj=layer, mode='w') as t:
            for name,data in rows.items():
                info=tarfile.TarInfo(name);info.size=len(data);t.addfile(info,io.BytesIO(data))
        with tarfile.open(self.root/'image.tar','w') as t:
            for name,data in [('manifest.json',json.dumps([{'Layers':['layer.tar']}]).encode()),('layer.tar',layer.getvalue())]:
                info=tarfile.TarInfo(name);info.size=len(data);t.addfile(info,io.BytesIO(data))
        (self.root/'inspect.json').write_text(json.dumps(config or self.config))
        return module.audit(self.root/'image.tar',self.root/'inspect.json')
    def test_minimal_elf_and_public_ca_pass(self):
        self.assertEqual(self.run_audit()['status'],'passed')
    def test_databases_keys_and_runtime_credentials_rejected(self):
        for name in ['app/admin.db','app/adc.json/application_default_credentials.json','app/admin.key','app/credential.clixml','app/token.token','root/.git/config']:
            with self.subTest(name=name),self.assertRaises(module.ImageAuditFailure):self.run_audit({name:b'not secret'})
    def test_nonroot_and_entrypoint_required(self):
        c=copy.deepcopy(self.config);c[0]['Config']['User']='root'
        with self.assertRaises(module.ImageAuditFailure):self.run_audit(config=c)
    def test_unexpected_environment_rejected(self):
        c=copy.deepcopy(self.config);c[0]['Config']['Env'].append('FIREBASE_AUTH_API_KEY=public-unit-only')
        with self.assertRaises(module.ImageAuditFailure):self.run_audit(config=c)
    def test_path_traversal_is_not_extracted(self):
        with self.assertRaises(module.ImageAuditFailure):self.run_audit({'../../escape':b'untrusted'})
    def test_wrong_architecture_rejected(self):
        c=copy.deepcopy(self.config);c[0]['Architecture']='arm64'
        with self.assertRaises(module.ImageAuditFailure):self.run_audit(config=c)
    def test_non_elf_executable_rejected(self):
        with self.assertRaises(module.ImageAuditFailure):self.run_audit({'app/server':b'MZ-synthetic-windows'})
    def test_exact_empty_oci_opaque_directory_marker_is_metadata(self):
        self.assertEqual(self.run_audit({'app/.wh..wh..opq':b''})['ociOpaqueDirectoryMarkers'],1)
    def test_marker_payload_and_other_application_files_rejected(self):
        for name,data in [('app/.wh..wh..opq',b'payload'),('app/.hidden',b''),('app/.wh.server',b'')]:
            with self.subTest(name=name),self.assertRaises(module.ImageAuditFailure):self.run_audit({name:data})
    def test_persistent_volumes_rejected(self):
        c=copy.deepcopy(self.config);c[0]['Config']['Volumes']={'/data':{}}
        with self.assertRaises(module.ImageAuditFailure):self.run_audit(config=c)

if __name__=='__main__':unittest.main()
