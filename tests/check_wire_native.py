"""Optional host-side check: run the actual Swift/C++ message encoders on Linux/macOS.
Requires swift, c++ and cryptography. No Apple SDK or ESP32 required.
"""
from pathlib import Path
import subprocess, tempfile
from test_protocol import msg, CLIENT, CHALLENGE
root=Path(__file__).resolve().parents[1]
# LabWire is the final enum in this source file.
s=(root/'Shared/AccessAdapter.swift').read_text(); enum=s[s.index('enum LabWire {'):]
c=(root/'firmware/src/main.cpp').read_text(); fun=c[c.index('static std::vector<uint8_t> message('):c.index('static bool sign(')]
expected=[msg('reader',CLIENT,CHALLENGE).hex(),msg('open',CLIENT,CHALLENGE).hex(),msg('result',CLIENT,CHALLENGE,1).hex()]
with tempfile.TemporaryDirectory() as d:
    p=Path(d)
    (p/'wire.swift').write_text('import Foundation\n'+enum+'''
let client = Data((0..<32).map { UInt8($0) })
let challenge = Data([1,2,3,4]+(32..<64).map { UInt8($0) })
for role in ["reader", "open", "result"] {
    print(LabWire.message(role, client: client, challenge: challenge, status: role == "result" ? 1 : nil).map { String(format: "%02x", $0) }.joined())
}
''')
    sw=subprocess.check_output(['swift',str(p/'wire.swift')],text=True).splitlines()
    (p/'wire.cpp').write_text('''#include <vector>
#include <array>
#include <cstdint>
#include <cstring>
#include <cstdio>
constexpr char READER_ID[]="door-01";
static std::array<uint8_t,32> clientNonce{};
static std::array<uint8_t,36> challengeBody{};
'''+fun+'''
int main(){for(int i=0;i<32;i++){clientNonce[i]=i;challengeBody[i+4]=i+32;} for(int i=0;i<4;i++) challengeBody[i]=i+1;
for(const char* role:{"reader","open","result"}) { auto v=message(role,strcmp(role,"result")==0?1:-1); for(auto b:v) printf("%02x",b); puts(""); }}
''')
    subprocess.run(['c++','-std=c++11',str(p/'wire.cpp'),'-o',str(p/'wire')],check=True)
    cpp=subprocess.check_output([str(p/'wire')],text=True).splitlines()
    assert sw==cpp==expected,(sw,cpp,expected)
print('Swift / C++ / Python: all three message encodings match byte for byte')
