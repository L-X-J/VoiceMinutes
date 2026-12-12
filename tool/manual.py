"""Build the portable Chinese illustrated user guide. Requires pandoc."""
from base64 import b64encode
from pathlib import Path
import subprocess
import sys
import html

root=Path(__file__).resolve().parent.parent
version=next(line.split()[1].split('+')[0] for line in (root/'pubspec.yaml').read_text().splitlines() if line.startswith('version:'))
docs_url=f'https://github.com/L-X-J/VoiceMinutes/blob/v{version}/docs/'
has_pricing=(root/'docs/models-prices.md').is_file()

def asset(path):
    image=root/path
    mime='svg+xml' if image.suffix=='.svg' else 'png'
    return 'data:image/'+mime+';base64,'+b64encode(image.read_bytes()).decode()

def article(name):
    source=(root/'docs'/name).read_text()
    pricing_href='#pricing' if has_pricing else docs_url+'models-prices.md'
    source=source.replace('(models-prices.md)', '('+pricing_href+')')
    source=source.replace('(models.md)', '(#models)')
    source=source.replace('(privacy.md)','(#privacy)').replace('src="key-guide.svg"', 'src="'+asset('docs/key-guide.svg')+'"')
    return subprocess.check_output(['pandoc','-f','gfm','-t','html5','--wrap=none'],input=source.encode()).decode()

pricing='<article id="pricing">'+article('models-prices.md')+'</article>' if has_pricing else ''
gallery=''.join('<figure><img alt="'+label+'" src="'+asset('docs/screens/'+name+'.png')+'"><figcaption>'+html.escape(label)+'</figcaption></figure>' for name,label in [('home','首页'),('recorder','录音与标记'),('import','本机导入进度'),('share','本次导入加密'),('minutes','可回听的纪要'),('transcript','逐字稿'),('speakers','本场发言人'),('settings','设置'),('models','模型与费用'),('key','百炼接入')])
page="""<!doctype html><html lang=zh-CN><meta charset=utf-8><meta name=viewport content="width=device-width, initial-scale=1"><title>声笺 · 使用指南</title>
<style>
*{box-sizing:border-box}body{background:#f6f6f5;color:#192824;font:16px/1.8 system-ui,sans-serif;max-width:994px;margin:0 auto;padding:3vw}header{display:flex;align-items:center;gap:12px;padding:12px 0;font-size:18px}header img{width:44px}header small{margin-left:auto}a,h2{color:#00675d}main{padding:3vw;background:white;border:1px solid #e4e7e6;border-radius:24px}section{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:12px}figure{margin:0;text-align:center;color:#405d55;font-size:14px}figure img{border-radius:16px;border:1px solid #dde5e3}img{max-width:100%;height:auto}td,th{border-bottom:1px solid #dde5e3;padding:10px;text-align:left;vertical-align:top}th{color:#00675d}table{border-collapse:collapse;width:100%}h2{margin-top:2em;font-size:20px}h1{font-size:26px}#privacy{margin-top:40px}body,td{overflow-wrap:anywhere}@media(max-width:610px){body{font-size:15px}section{grid-template-columns:repeat(2,minmax(0,1fr))}header small{font-size:12px}td,th{padding:6px}main{padding:4vw}}@media print{#privacy{break-before:page}section,figure,tr{break-inside:avoid}}
</style><header><img src="__icon__"><b>声笺</b> VoiceMinutes <small>Android · __version__</small></header>
<main><section>"""+gallery+"""</section><p><small>以上界面采用虚构的会议数据进行演示。首次打开时会议库为空。界面随版本变化，以本机为准。</small></p>"""+article('guide.md')+'<article id="models">'+article('models.md')+'</article>'+pricing+'<article id="privacy">'+article('privacy.md')+'</article></main></html>'
Path(sys.argv[1]).write_text(page.replace("__version__", html.escape(version)).replace("__icon__", asset("assets/branding/icon-rounded.png")))
