"""Reference model and wire-format tests, NOT an embedded firmware simulator."""
import unittest, hashlib
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec, utils
from cryptography.exceptions import InvalidSignature

ID = b'door-01'
CLIENT = bytes(range(32))
CHALLENGE = bytes.fromhex('01020304') + bytes(range(32,64))
def msg(role,client,body,status=None):
    return b'OneKey/v1/' + role.encode() + b'\0' + ID + client + body + (b'' if status is None else bytes([status]))
def sign(key,m):
    r,s=utils.decode_dss_signature(key.sign(m,ec.ECDSA(hashes.SHA256())))
    return r.to_bytes(32,'big')+s.to_bytes(32,'big')
def valid(key,m,raw):
    try:
        if len(raw)!=64: return False
        key.verify(utils.encode_dss_signature(int.from_bytes(raw[:32],'big'),int.from_bytes(raw[32:],'big')),m,ec.ECDSA(hashes.SHA256()))
        return True
    except (InvalidSignature, ValueError): return False
def frames(op,blob): return [bytes([op,i//16])+blob[i:i+16] for i in range(0,len(blob),16)]
class Test(unittest.TestCase):
    def setUp(self): self.reader=ec.generate_private_key(ec.SECP256R1()); self.client=ec.generate_private_key(ec.SECP256R1())
    def test_roundtrip(self):
        c=sign(self.reader,msg('reader',CLIENT,CHALLENGE)); p=sign(self.client,msg('open',CLIENT,CHALLENGE)); r=sign(self.reader,msg('result',CLIENT,CHALLENGE,1))
        self.assertEqual(len(CHALLENGE+c),100); self.assertEqual(len(b'\x01'+r),65)
        self.assertTrue(valid(self.reader.public_key(),msg('reader',CLIENT,CHALLENGE),c))
        self.assertTrue(valid(self.client.public_key(),msg('open',CLIENT,CHALLENGE),p))
        self.assertTrue(valid(self.reader.public_key(),msg('result',CLIENT,CHALLENGE,1),r))
        self.assertEqual(b''.join(x[2:] for x in frames(2,p)),p)
        self.assertTrue(all(len(x)==18 for x in frames(1,CLIENT)+frames(2,p)))
    def test_wrong_device_or_reader(self):
        other=ec.generate_private_key(ec.SECP256R1()); p=sign(self.client,msg('open',CLIENT,CHALLENGE)); c=sign(other,msg('reader',CLIENT,CHALLENGE))
        self.assertFalse(valid(other.public_key(),msg('open',CLIENT,CHALLENGE),p))
        self.assertFalse(valid(self.reader.public_key(),msg('reader',CLIENT,CHALLENGE),c))
    def test_replay_modified_nonce_role_result(self):
        p=sign(self.client,msg('open',CLIENT,CHALLENGE)); r=sign(self.reader,msg('result',CLIENT,CHALLENGE,1))
        self.assertFalse(valid(self.client.public_key(),msg('open',CLIENT,CHALLENGE[:-1]+b'\x00'),p))
        self.assertFalse(valid(self.client.public_key(),msg('open',b'\xff'+CLIENT[1:],CHALLENGE),p))
        self.assertFalse(valid(self.client.public_key(),msg('reader',CLIENT,CHALLENGE),p))
        self.assertFalse(valid(self.reader.public_key(),msg('result',CLIENT,CHALLENGE,0),r))
    def test_reader_local_expiry_model(self):
        # Wrap-safe 32-bit uptime comparison, same rule as firmware.
        fresh=lambda live, now, issued: live and ((now-issued)&0xffffffff)<10000
        self.assertTrue(fresh(True,0x00000010,0xfffffff0))
        self.assertFalse(fresh(True,11000,1000)); self.assertFalse(fresh(False,1001,1000))
if __name__=='__main__': unittest.main(verbosity=2)
