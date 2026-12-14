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
    source=source.replace('(models.md#', '(#').replace('(models-prices.md#', '(#')
    for link in ('web-files.md','data-migration.md','web-ai.md'):
        source=source.replace(']('+link+')', ']('+docs_url+link+')')
    return subprocess.check_output(['pandoc','-f','gfm','-t','html5','--wrap=none'],input=source.encode()).decode()

pricing='<article id="pricing">'+article('models-prices.md')+'</article>' if has_pricing else ''
def figure(path, label):
    label = html.escape(label)
    return (f'<figure><img alt="{label}" src="{asset(path)}">'
            f'<figcaption>{label}</figcaption></figure>')

desktop = ''.join(
    figure(path, label)
    for name, label in [
        ('onboarding', '首次使用网页版'),
        ('desktop', '会议库、逐字稿与会议纪要'),
        ('demo-delete', '清除前核对内置演示会议'),
        ('settings', '在工作区上方打开设置'),
        ('markdown', '自由 Markdown 纪要'),
        ('prompt-hint', '第一次生成纪要后自定义提示词'),
        ('revision', '核对结构化纪要的修订草稿'),
        ('markdown-revision', '自由 Markdown 修订预览'),
        ('usage', '单场会议用量与费用（模拟服务响应）'),
        ('export', '选择导出内容与实时预览'),
        ('about', '开发者与项目地址'),
        ('download', '在网页版下载 Android 客户端（示例附件和大小）'),
        ('mobile', '窄屏布局'),
        ('mobile-export', '手机宽度下全屏导出'),
        ('mobile-revision', '手机宽度下输入修订要求'),
        ('dark', '深色主题'),
    ]
    if (path := root / 'docs/screens' / version / (name + '.png')).is_file()
)
if not desktop:
    desktop = figure('docs/screens/1.1/desktop.png', '1.1.0 网页版工作区示意')

screens = [
    ('onboarding', '首次引导'), ('home', '首页'), ('recorder', '录音与标记'),
    ('review', '短录音确认'), ('share', '分享导入加密'), ('import', '本机导入进度'),
    ('speaker-progress', '转写完成后核对发言人'), ('speaker-review', '生成纪要时改名'),
    ('minutes', '可回听的纪要'), ('transcript', '逐字稿'), ('speakers', '本场发言人'),
    ('edit', '编辑待办事项'), ('revision', '对话修订示例'), ('export-options', '选择导出内容'),
    ('export-preview', '核对导出预览'),
]
gallery = ''.join(
    figure('docs/screens/' + name + '.png', label) for name, label in screens
)
page="""<!doctype html><html lang=zh-CN><meta charset=utf-8><meta name=viewport content="width=device-width, initial-scale=1"><title>声笺 · 使用指南</title>
<style>
*{box-sizing:border-box}body{background:#f6f6f5;color:#192824;font:16px/1.8 system-ui,sans-serif;max-width:994px;margin:0 auto;padding:3vw}header{display:flex;align-items:center;gap:12px;padding:12px 0;font-size:18px}header img{width:44px}header small{margin-left:auto}a,h2{color:#00675d}nav{display:flex;flex-wrap:wrap;gap:8px 20px;margin-bottom:18px}main{padding:3vw;background:white;border:1px solid #e4e7e6;border-radius:24px}section{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:12px}figure{margin:0;text-align:center;color:#405d55;font-size:14px}figure img{border-radius:16px;border:1px solid #dde5e3}img{max-width:100%;height:auto}td,th{border-bottom:1px solid #dde5e3;padding:10px;text-align:left;vertical-align:top}th{color:#00675d}table{border-collapse:collapse;width:100%}h2{margin-top:2em;font-size:20px}h1{font-size:26px}#privacy{margin-top:40px}body,td{overflow-wrap:anywhere}@media(max-width:610px){body{font-size:15px}section{grid-template-columns:repeat(2,minmax(0,1fr))}header small{font-size:12px}td,th{padding:6px}main{padding:4vw}}@media print{#privacy{break-before:page}figure,tr{break-inside:avoid}}
</style><header><img src="__icon__"><b>声笺</b> VoiceMinutes <small>Web · Android · iOS · __version__</small></header>
<main>
<nav><a href="#guide">跳到使用步骤</a><a href="#models">转写与发言人</a><a href="#privacy">隐私与数据</a></nav>
<p><small>下图使用虚构会议和模拟修订回复。移动端首次打开时会议库为空，网页版提供合成示例。完整设置页和长列表可在手机上滚动查看。</small></p>
__desktop__
<details><summary>查看移动端录音与结构化纪要操作示意（1.0.6 历史界面）</summary>
<section>"""+gallery+"""</section></details><article id="guide">"""+article('guide.md')+'</article>'+'<article id="models">'+article('models.md')+'</article>'+pricing+'<article id="privacy">'+article('privacy.md')+'</article></main></html>'
Path(sys.argv[1]).write_text(page.replace("__version__", html.escape(version)).replace("__desktop__", desktop).replace("__icon__", asset("assets/branding/icon-rounded.png")))
