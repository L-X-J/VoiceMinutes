"""Inspect an APK for bundled offline transcription models, ABI consistency and Android 16KiB support."""
import struct
import sys
import zipfile
from pathlib import Path

def check(path):
    with zipfile.ZipFile(path) as apk:
        assert apk.testzip() is None, 'bad APK zip'
        prefix = 'assets/flutter_assets/assets/models/'
        models = {
            'nemotron-3-diarization.int8.onnx', 'x-asr-encoder.onnx',
            'x-asr-decoder.onnx', 'x-asr-joiner.onnx',
        }
        assert {f for f in apk.namelist() if f.endswith('.onnx')} == {
            prefix + name for name in models
        }
        for name in models | {'x-asr-tokens.txt'}:
            assert apk.getinfo(prefix + name).file_size > 0, name
        abis = {}
        for f in apk.namelist():
            assert not f.endswith(('.p12','.jks','.pem','.keystore','.env')), f
            if not f.startswith('lib/') or not f.endswith('.so'):
                continue
            _, abi, name = f.split('/')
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
