"""Public test vectors only; imports frozen peer functions, no key files or cloud IO."""
import sys,json,time,hashlib,os
from pathlib import Path
ROOT=Path(__file__).resolve().parents[2]
peer=Path(os.environ.get('CARES_MESH_SOURCE',str(ROOT/'.dart_tool/step112c/peer'))).resolve()
if not (peer/'tools/admin-notice/notice_format.py').is_file() or not (peer/'tools/admin-notice/admin_notice_tool.py').is_file():
 raise SystemExit('READONLY_PEER_SOURCE_REQUIRED: set CARES_MESH_SOURCE to the documented communication source')
sys.path.insert(0,str(peer/'tools/admin-notice'))
from admin_notice_tool import notice_writes,notice_record,targeted_record,Installation
import notice_format as nf
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey
from step112d_python_notice_adapter import replacement_guards
project=sys.argv[1]
if not project.startswith('demo-'):raise SystemExit('LOCAL_EMULATOR_ONLY')
key=Ed25519PrivateKey.from_private_bytes(hashlib.sha256(b'PUBLIC STEP112D PYTHON TEST ONLY').digest())
now=int(time.time()*1000); seed=hashlib.sha256(b'PUBLIC STEP112D PYTHON DEVICE').digest();receiver=X25519PrivateKey.from_private_bytes(seed)
device=Installation('resident','0123456789ab',nf.raw_public(receiver),now)
def make(id,content,original=None,targeted=False):
 mid=bytes.fromhex(id);rep=bytes.fromhex(original) if original else nf.NO_REPLACES
 kw=dict(key_id=1,level=1,message_id=mid,issued_at=now,expires_at=now+3600000,content=content,replaces=rep)
 wire=nf.build_targeted(key,recipients=[device.notice_public_key],**kw) if targeted else nf.build_broadcast(key,**kw)
 nf.verify(nf.raw_public(key),wire)
 rec=targeted_record(level=1,content=content,issued_at=now,expires_at=now+3600000,batch_id=mid,uids=['resident'],handles=[],devices=[device],replaces=rep) if targeted else notice_record(kind=1,level=1,content=content,issued_at=now,expires_at=now+3600000,replaces=rep,batch_id=mid)
 return notice_writes(project,message_id=mid,wire=wire,record=rec,uid='admin')
a=make('112d000000000001','Python baseline');b=make('112d000000000002','Python correction','112d000000000001');c=make('112d000000000003','','112d000000000002');t=make('112d000000000004','Python targeted',targeted=True)
print(json.dumps({'publicKey':nf.raw_public(key).hex(),'plain':a,'targeted':t,'correctionLegacy':b,'correction':replacement_guards(project,'admin',b),'withdrawal':replacement_guards(project,'admin',c)}))
