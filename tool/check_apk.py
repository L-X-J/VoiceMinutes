"""Check APK/AAB assets, runtime libraries, ABIs and Android 16 KiB alignment."""
import struct
import sys
import zipfile
from pathlib import Path

def check(path):
    with zipfile.ZipFile(path) as apk:
        assert apk.testzip() is None, 'bad Android package'
        base = 'base/' if Path(path).suffix == '.aab' else ''
        prefix = base + 'assets/flutter_assets/assets/'
        assets = Path(__file__).resolve().parents[1] / 'assets'
        for file in (assets / 'offline_asr').iterdir():
            if file.suffix in ('.json', '.NOTICE', '.LICENSE') or file.name == 'silero_vad.onnx':
                assert apk.read(prefix + 'offline_asr/' + file.name) == file.read_bytes(), file.name
        assert apk.getinfo(prefix + 'probe.wav').file_size > 0
        abis = {}
        for f in apk.namelist():
            assert not f.endswith(('.p12','.jks','.pem','.keystore','.env')), f
            if f == prefix + 'offline_asr/silero_vad.onnx':
                continue
            assert not f.lower().endswith(('.onnx', 'x-asr-tokens.txt', '.tar.bz2')), f
            if not f.startswith(base + 'lib/') or not f.endswith('.so'):
                continue
            _, abi, name = f[len(base):].split('/')
            abis.setdefault(abi,set()).add(name)
            with apk.open(f) as fp:
                data = fp.read(8192)
            assert data[:4]==b'\x7fELF',f
            is64 = data[4]==2
            pos=struct.unpack_from('<Q' if is64 else '<I',data,32 if is64 else 28)[0]
            size,num=struct.unpack_from('<HH',data,54 if is64 else 42)
            for i in range(num):
                at = pos+i*size
                if struct.unpack_from('<I',data,at)[0]!=1:
                    continue
                align=struct.unpack_from('<Q' if is64 else '<I',data,at+(48 if is64 else 28))[0]
                if abi in ('arm64-v8a','x86_64'):
                    assert align>=16384,(f,align)
        required={'libapp.so','libflutter.so','libvm_import.so','libonnxruntime.so','libsherpa-onnx-c-api.so'}
        if Path(path).stem == 'app-debug':
            # The CI arm64 JIT build also carries transitive libraries for
            # other ABIs, but only packages the arm64 Flutter engine.
            assert 'libflutter.so' in abis['arm64-v8a']
            assert apk.getinfo(base + 'assets/flutter_assets/kernel_blob.bin').file_size > 0
            required -= {'libapp.so', 'libflutter.so'}
        if Path(path).name.endswith('-arm64.apk'):
            assert set(abis) == {'arm64-v8a'}, abis.keys()
        elif Path(path).name.startswith('VoiceMinutes-'):
            assert set(abis) == {'arm64-v8a', 'armeabi-v7a', 'x86_64'}, abis.keys()
        else:
            assert 'arm64-v8a' in abis
        for abi, files in abis.items():
            assert required <= files, (abi,required-files)
        print(Path(path).name, {abi:len(files) for abi,files in abis.items()},'PASS')
if __name__=='__main__':
    for path in sys.argv[1:]:
        check(path)
