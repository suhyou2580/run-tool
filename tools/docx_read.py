import zipfile, re, sys
p = sys.argv[1]
z = zipfile.ZipFile(p)
xml = z.read("word/document.xml").decode("utf-8", "replace")
paras = re.split(r"</w:p>", xml)
out = []
for para in paras:
    texts = re.findall(r"<w:t[^>]*>(.*?)</w:t>", para, re.S)
    line = "".join(texts)
    line = line.replace("&amp;", "&").replace("&lt;", "<").replace("&gt;", ">").replace("&quot;", '"').replace("&apos;", "'")
    out.append(line)
txt = "\n".join(out)
txt = re.sub(r"\n{3,}", "\n\n", txt)
print(txt)