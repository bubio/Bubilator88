#!/usr/bin/env python3
"""
Write the character table the Windows screen reader uses with PP-OCRv6 small.

Usage:
    python scripts/make_ppocr_dict.py <inference.yml>

<inference.yml> comes with the model:
https://huggingface.co/PaddlePaddle/PP-OCRv6_small_rec_onnx (Apache-2.0).

The table has one row per output class, starting with the CTC blank. The model
reads fifty languages, a PC-8801 shows Shift_JIS: rows for other characters are
left empty, and the reader never picks them. A leading tab marks a JIS level 2
kanji. Those are mostly old forms of common ones (搜 for 捜), so the reader
prefers a level 1 kanji unless the score is clear. The common old forms are
written as their present form right away, and half-width katakana as full-width
ones with combining voicing marks.
"""

import sys
import unicodedata
from pathlib import Path

OUTPUT = Path(__file__).resolve().parents[1] / 'windows/Bubilator88.Windows/Ocr/PP-OCRv6-small.txt'

OLD_FORMS = (
  '亞亜惡悪壓圧圍囲爲為醫医壹壱飮飲隱隠營営榮栄衞衛驛駅圓円鹽塩緣縁應応歐欧毆殴奧奥橫横'
  '溫温穩穏假仮價価畫画會会繪絵壞壊懷懐擴拡殼殻覺覚學学嶽岳樂楽勸勧卷巻歡歓觀観關関陷陥'
  '巖巌顏顔歸帰氣気龜亀僞偽戲戯犧犠舊旧據拠擧挙虛虚峽峡挾挟狹狭鄕郷曉暁區区驅駆勳勲薰薫'
  '徑径惠恵溪渓經経繼継莖茎螢蛍輕軽鷄鶏藝芸擊撃缺欠儉倹劍剣圈圏檢検權権獻献縣県險険顯顕'
  '驗験嚴厳效効廣広恆恒黃黄鑛鉱號号國国濟済碎砕齋斎劑剤櫻桜册冊雜雑參参慘惨棧桟蠶蚕贊賛'
  '殘残絲糸齒歯兒児辭辞濕湿實実舍舎寫写釋釈壽寿收収從従澁渋獸獣縱縦肅粛處処緖緒敍叙奬奨'
  '將将燒焼稱称證証乘乗剩剰壤壌孃嬢條条淨浄疊畳穰穣讓譲釀醸囑嘱觸触寢寝愼慎晉晋眞真盡尽'
  '圖図粹粋醉酔隨随髓髄數数樞枢聲声靜静齊斉攝摂竊窃專専戰戦淺浅潛潜纖繊踐践錢銭禪禅雙双'
  '壯壮搜捜插挿爭争總総聰聡莊荘裝装騷騒臟臓藏蔵屬属續続墮堕體体對対帶帯滯滞臺台瀧滝擇択'
  '澤沢單単擔担膽胆團団彈弾斷断癡痴遲遅晝昼蟲虫鑄鋳廳庁聽聴鎭鎮遞逓鐵鉄轉転點点傳伝黨党'
  '盜盗燈灯當当鬪闘獨独讀読屆届繩縄貳弐惱悩腦脳霸覇廢廃拜拝賣売麥麦發発髮髪拔抜蠻蛮祕秘'
  '濱浜甁瓶拂払佛仏變変邊辺舖舗寶宝豐豊沒没飜翻槇槙萬万滿満默黙彌弥譯訳藥薬與与譽誉搖揺'
  '樣様謠謡來来賴頼亂乱覽覧龍竜兩両獵猟壘塁勵励禮礼隸隷靈霊齡齢戀恋爐炉勞労樓楼祿禄錄録'
  '灣湾綠緑淚涙曆暦歷歴鍊錬德徳增増橫横淸清靑青說説'
)
PRESENT_FORM = dict(zip(OLD_FORMS[::2], OLD_FORMS[1::2]))


def unquote(value):
  if len(value) >= 2 and value[0] == value[-1] == "'":
    return value[1:-1].replace("''", "'")
  return value


def row(char):
  char = PRESENT_FORM.get(char, char)
  try:
    code = char.encode('cp932')
  except UnicodeEncodeError:
    return ''
  if '\uff61' <= char <= '\uff9f':
    char = unicodedata.normalize('NFKC', char)
  return ('\t' if len(code) == 2 and 0x989F <= int.from_bytes(code, 'big') <= 0xEAA4 else '') + char


def main():
  # Split on LF only: the table itself contains other line separators.
  lines = Path(sys.argv[1]).read_text(encoding='utf-8').split('\n')
  start = lines.index('  character_dict:') + 1
  chars = []
  for line in lines[start:]:
    if not line.startswith('  - '):
      break
    chars.append(unquote(line[4:]))
  rows = [''] + [row(c) for c in chars] + [' ']
  OUTPUT.write_text('\n'.join(rows), encoding='utf-8', newline='\n')
  print(len(rows), 'classes,', sum(bool(r) for r in rows), 'readable')


if __name__ == '__main__':
  main()
