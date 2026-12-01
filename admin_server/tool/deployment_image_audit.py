"""Read-only audit of a docker-save archive; never extracts or executes files."""
import hashlib, io, json, re, sys, tarfile
from pathlib import Path, PurePosixPath

class ImageAuditFailure(Exception):
    pass

def audit(archive_path, inspect_path):
    images = json.loads(Path(inspect_path).read_text(encoding='utf-8'))
    if not isinstance(images, list) or len(images) != 1:
        raise ImageAuditFailure('IMAGE_INSPECT_SCOPE_REJECTED')
    image = images[0]
    config = image.get('Config', {})
    if image.get('Os') != 'linux' or image.get('Architecture') != 'amd64':
        raise ImageAuditFailure('LINUX_AMD64_REQUIRED')
    if config.get('User') != '65532:65532' or config.get('Entrypoint') != ['/app/server']:
        raise ImageAuditFailure('IMAGE_NONROOT_ENTRYPOINT_REQUIRED')
    env = dict(v.split('=', 1) for v in config.get('Env', []))
    if env.get('PORT') != '8080' or env.get('DEPLOYMENT_CONTAINER') != 'true' or set(env) - {'PORT', 'DEPLOYMENT_CONTAINER', 'PATH'}:
        raise ImageAuditFailure('IMAGE_ENVIRONMENT_REJECTED')
    if config.get('Volumes'):
        raise ImageAuditFailure('IMAGE_PERSISTENT_VOLUME_REJECTED')
    files, app, total, entries, opaque_markers = set(), None, 0, 0, 0
    def safe_name(name):
        p = PurePosixPath(name)
        if p.is_absolute() or '..' in p.parts:
            raise ImageAuditFailure('IMAGE_ARCHIVE_PATH_REJECTED')
        return p.as_posix().removeprefix('./')
    with tarfile.open(archive_path, 'r:*') as outer:
        manifest = json.load(outer.extractfile('manifest.json'))
        if len(manifest) != 1 or len(manifest[0]['Layers']) > 20:
            raise ImageAuditFailure('IMAGE_LAYER_SCOPE_REJECTED')
        for layer in manifest[0]['Layers']:
            safe_name(layer)
            member = outer.getmember(layer)
            if member.size > 256 * 1024 * 1024:
                raise ImageAuditFailure('IMAGE_LAYER_SIZE_REJECTED')
            with tarfile.open(fileobj=outer.extractfile(member), mode='r|*') as inner:
                for item in inner:
                    entries += 1
                    name = safe_name(item.name)
                    if entries > 10000 or item.isdev():
                        raise ImageAuditFailure('IMAGE_ENTRY_SCOPE_REJECTED')
                    if item.isdir():
                        continue
                    # OCI opaque-directory metadata is not an application file.
                    # Permit only the zero-byte regular marker created for /app by Docker COPY.
                    if name == 'app/.wh..wh..opq' and item.isfile() and item.size == 0:
                        opaque_markers += 1
                        continue
                    low = name.lower()
                    parts = PurePosixPath(low).parts
                    if any(x in parts for x in ('.git', '.dart_tool', 'node_modules', 'data', 'backup', 'backups', 'tests', 'test')) or re.search(r'\.(?:db|sqlite|sqlite3|key|p12|pfx|token|dart)(?:$|[.\-])', low) or any(x in low for x in ('application_default_credentials', 'credential.clixml', 'dpapi', 'service-account.json', 'service_account.json')):
                        raise ImageAuditFailure('IMAGE_FORBIDDEN_FILE_REJECTED')
                    if low.endswith('.pem') and not (low.startswith('etc/ssl/certs/') or low.startswith('usr/lib/ssl/')):
                        raise ImageAuditFailure('IMAGE_PRIVATE_CERT_PATH_REJECTED')
                    if low.startswith('app/') and low != 'app/server':
                        raise ImageAuditFailure('IMAGE_APPLICATION_FILES_REJECTED:' + name)
                    if item.size > 64 * 1024 * 1024:
                        raise ImageAuditFailure('IMAGE_FILE_SIZE_REJECTED')
                    total += item.size
                    if total > 256 * 1024 * 1024:
                        raise ImageAuditFailure('IMAGE_TOTAL_SIZE_REJECTED')
                    files.add(name)
                    if item.isfile():
                        content = inner.extractfile(item).read()
                        if re.search(rb'-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----\s+[A-Za-z0-9+/=\r\n]{64,}', content):
                            raise ImageAuditFailure('IMAGE_PRIVATE_MATERIAL_REJECTED')
                        if name == 'app/server':
                            app = content
    if app is None or app[:5] != b'\x7fELF\x02' or app[18:20] != b'\x3e\x00':
        raise ImageAuditFailure('IMAGE_LINUX_ELF_X64_REQUIRED')
    return {'status': 'passed', 'platform': 'linux/amd64', 'nonRoot': True, 'runtimeFiles': len(files), 'rootfsBytes': total, 'executableBytes': len(app), 'executableSha256': hashlib.sha256(app).hexdigest(), 'credentialOrDatabaseFilesFound': False, 'persistentBusinessVolume': False, 'officialPublicCaCertificatesAllowed': True, 'ociOpaqueDirectoryMarkers': opaque_markers}

if __name__ == '__main__':
    try:
        result = audit(sys.argv[1], sys.argv[2])
        Path(sys.argv[3]).write_text(json.dumps(result, indent=2), encoding='utf-8')
        print(json.dumps(result))
    except (ImageAuditFailure, OSError, ValueError, KeyError, tarfile.TarError) as error:
        code = str(error) if isinstance(error, ImageAuditFailure) else 'IMAGE_AUDIT_FAILED_RAW_SUPPRESSED'
        print(json.dumps({'status': 'failed', 'code': code}))
        sys.exit(1)
