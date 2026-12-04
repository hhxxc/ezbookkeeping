# -*- coding: utf-8 -*-
"""生成可直接并入 Assets.xcassets 的 imageset 目录树。

关键参数：
  preserves-vector-representation = true  单张 PDF 即可任意尺寸不失真
  template-rendering-intent = template    由 SwiftUI foregroundColor / .tint 染色
"""
import json
import os
import shutil
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gen_icons as G

ROOT = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(ROOT, "Assets", "HomeIcons")

CONTENTS = {
    "images": [{"filename": "__PDF__", "idiom": "universal"}],
    "info": {"author": "xcode", "version": 1},
    "properties": {
        "preserves-vector-representation": True,
        "template-rendering-intent": "template",
    },
}


def main():
    icons = G.build_icons()
    if os.path.isdir(OUT):
        shutil.rmtree(OUT)
    os.makedirs(OUT)
    for name in icons:
        iset = os.path.join(OUT, name + ".imageset")
        os.makedirs(iset)
        with open(os.path.join(iset, name + ".pdf"), "wb") as f:
            f.write(G.to_pdf(icons[name]))
        meta = json.loads(json.dumps(CONTENTS))
        meta["images"][0]["filename"] = name + ".pdf"
        with open(os.path.join(iset, "Contents.json"), "w", encoding="utf-8") as f:
            json.dump(meta, f, ensure_ascii=False, indent=2)
            f.write("\n")
    # 分组目录本身的 Contents.json（Xcode 的文件夹分组需要）
    with open(os.path.join(OUT, "Contents.json"), "w", encoding="utf-8") as f:
        json.dump({"info": {"author": "xcode", "version": 1}}, f, indent=2)
        f.write("\n")
    print("imagesets:", len(icons), "->", OUT)


if __name__ == "__main__":
    main()
