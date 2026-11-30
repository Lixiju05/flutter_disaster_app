"""PUBLIC synthetic compression fixtures, never use these keys outside tests.
Independent Python zlib/Ed25519 reference for BinaryProtocol.kt (main 8967e912).
Run from admin_server with the pre-existing local step105_py environment.
"""
from pathlib import Path
import base64, hashlib, json, struct, zlib
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat
seed=lambda label:hashlib.sha256(('hucares-step106-public-test/'+label).encode()).digest()
signer=Ed25519PrivateKey.from_private_bytes(seed('sign'))
public=signer.public_key().public_bytes(Encoding.Raw,PublicFormat.Raw)
noise=X25519PrivateKey.from_private_bytes(seed('noise')).public_key().public_bytes(Encoding.Raw,PublicFormat.Raw)
peer=hashlib.sha256(noise).digest()[:8]
handle=bytes.fromhex('aabbccddeeff')
stamp=1795651200000

def pad(b):
    n=next((x for x in (256,512,1024,2048) if len(b)+16<=x),len(b))-len(b)
    return b+bytes([n])*n if 0<n<=255 else b

def compressed(data,kind='raw',level=6,strategy=zlib.Z_DEFAULT_STRATEGY):
    c=zlib.compressobj(level,zlib.DEFLATED,-15 if kind=='raw' else 15,strategy=strategy)
    return c.compress(data)+c.flush()

def packet(kind,payload,version=1,wrap='raw',level=6,strategy=zlib.Z_DEFAULT_STRATEGY,declared=None,alter=None,ttl=7):
    blob=compressed(payload,wrap,level,strategy)
    if alter: blob=alter(blob)
    size=len(payload) if declared is None else declared
    wire=struct.pack('>H' if version==1 else '>I',size)+blob
    def header(flags,ttl):
        return bytes([version,kind,ttl])+struct.pack('>Q',stamp)+bytes([flags])+struct.pack('>H' if version==1 else '>I',len(wire))+peer
    signature=signer.sign(pad(header(4,0)+wire))
    return pad(header(6,ttl)+wire+signature)

health=bytes([1,3])+handle+bytes([2,3])+struct.pack('>iiI',239520711,1209278490,stamp//1000)
announce=bytes([1,9])+b'synthetic'+bytes([2,32])+noise+bytes([3,32])+public
packets={
 'rawV1':packet(0x30,health), 'rawV2':packet(0x30,health,version=2),
 'zlibV1':packet(0x30,health,wrap='zlib'), 'storedV2':packet(0x30,health,version=2,level=0),
 'announcement':packet(1,announce),
 'truncated':packet(0x30,health,alter=lambda x:x[:-1]),
 'trailing':packet(0x30,health,alter=lambda x:x+b'\x00'),
 'underDeclared':packet(0x30,health,declared=len(health)-1),
 'overDeclared':packet(0x30,health,declared=len(health)+1),
 'zeroDeclared':packet(0x30,health,declared=0),
 'hugeDeclared':packet(0x30,health,version=2,declared=10485760),
 'bomb':packet(0x30,b'A'*200000,version=2,declared=22),
 'badChecksum':packet(0x30,health,wrap='zlib',alter=lambda x:x[:-1]+bytes([x[-1]^1])),
}
# Dynamic Huffman, fixed Huffman and stored blocks verified independently too.
samples=[]
for name,data,level,strategy in [
 ('dynamic',(b'the quick brown fox, synthetic only\n'*160),6,zlib.Z_DEFAULT_STRATEGY),
 ('fixed',b'public fixture'*55,6,zlib.Z_FIXED),
 ('stored',bytes(range(256))*3,0,zlib.Z_DEFAULT_STRATEGY)]:
    samples.append({'name':name,'data':base64.b64encode(data).decode(), 'raw':base64.b64encode(compressed(data,level=level,strategy=strategy)).decode()})
obj={'description':'PUBLIC independent Python compression and signatures; no production data or private seed serialized',
     'packets':{k:base64.b64encode(v).decode() for k,v in packets.items()},'samples':samples}
Path('test/support/step107_mesh_vectors.json').write_text(json.dumps(obj,indent=2)+'\n',encoding='utf-8')
print('Public compression vectors generated (no credentials).')
