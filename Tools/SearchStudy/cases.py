import random
from pathlib import Path

# Explicit manual associations. Includes conflicts and unseen pairs.
associations = """安排 时间
参加 实践
童话 世界
播种 时节
数学 公式
加入 公司
珍惜 友谊
换洗 衣服
收到 邮件
点击 右键
听取 建议
跑步 计时
今天 喝茶
明天 学习
晚上 散步
一起 吃饭
周末 出门
下午 看书"""

def cases():
    words = (Path(__file__).resolve().parents[1]/'M7/words.txt').read_text().splitlines()
    for row in words:
        keys, left, goal = row.split()
        yield 'word', keys, goal, left
    for row in """安排 an pai 时间 shi jian
参加 can jia 实践 shi jian
童话 tong hua 世界 shi jie
播种 bo zhong 时节 shi jie
数学 shu xue 公式 gong shi
加入 jia ru 公司 gong si
珍惜 zhen xi 友谊 you yi
换洗 huan xi 衣服 yi fu
收到 shou dao 邮件 you jian
点击 dian ji 右键 you jian
听取 ting qu 建议 jian yi
跑步 pao bu 计时 ji shi
今天 jin tian 喝茶 he cha
明天 ming tian 学习 xue xi
晚上 wan shang 散步 san bu
一起 yi qi 吃饭 chi fan
周末 zhou mo 出门 chu men
下午 xia wu 看书 kan shu
明天 ming tian 出门 chu men
周末 zhou mo 学习 xue xi
下午 xia wu 散步 san bu
晚上 wan shang 看书 kan shu
今天 jin tian 吃饭 chi fan
一起 yi qi 喝茶 he cha
认真 ren zhen 练习 lian xi
保持 bao chi 联系 lian xi
明年 ming nian 毕业 bi ye
提前 ti qian 预订 yu ding
一起 yi qi 游泳 you yong
打开 da kai 电脑 dian nao
打包 da bao 行李 xing li
洗好 xi hao 水果 shui guo""".splitlines():
        a,b,c,d,e,f = row.split()
        keys = b+c+e+f
        goal = a+d
        yield 'full', keys, goal, '我们'
        yield 'mixed', b+c+e[0]+f[0], goal, '我们'
        yield 'short', b[0]+c[0]+e[0]+f[0], goal, '我们'
        yield 'nine', keys.translate(str.maketrans('abcdefghijklmnopqrstuvwxyz','22233344455566677778889999')), goal, '我们'
        yield 'long', 'women'+keys+'ba', '我们'+goal+'吧', '好'
        yield 'left', e+f+'ba', d+'吧', a
        i = next(i for i in range(len(b),len(keys)-1) if keys[i]!=keys[i+1])
        yield 'swap',keys[:i]+keys[i+1]+keys[i]+keys[i+2:],goal,'我们'

def phrases(n, hot):
    chars = '茶花山水风雨书香春秋冬夏云海星月树林米饭'
    syll = 'cha hua shan shui feng yu shu xiang chun qiu dong xia yun hai xing yue shu lin mi fan'.split()
    rng = random.Random(140)
    ids = rng.sample(range(len(chars)**4), n)
    out = []
    for i,k in enumerate(ids):
        ix = [(k//(len(chars)**j))%len(chars) for j in range(4)]
        text = ''.join(chars[j] for j in ix)
        code = ' '.join(syll[j] for j in ix)
        if not hot:
            j = i % len(chars)
            text,code = chars[j]+text,syll[j]+" "+code
        else:
            text,code = '今'+text,'jin '+code
        out.append((text,code,1+int(100/(i+1))))
    return out

def scoring():
    for row in cases():
        if row[0]!='nine':
            yield row
    for line in (Path(__file__).resolve().parents[1]/'M7/pairs.txt').read_text().splitlines():
        clean, typo, target = line.split()
        yield 'clean36', clean, target, '-'
        yield 'typo36', typo, target, '-'

def holdout():
    for line in """准备 早餐 zhunbei zao can
买点 牛奶 maidian niu nai
预订 酒店 yuding jiu dian
记得 带伞 jide dai san
整理 房间 zhengli fang jian
学习 音乐 xuexi yin yue
打开 窗户 dakai chuang hu
下楼 取件 xialou qu jian
早点 休息 zaodian xiu xi
准备 考试 zhunbei kao shi
参加 比赛 canjia bi sai
复习 功课 fuxi gong ke
打印 文件 dayin wen jian
保存 照片 baocun zhao pian
制作 蛋糕 zhizuo dan gao
清洗 餐具 qingxi can ju
帮忙 搬家 bangmang ban jia
记下 地址 jixia di zhi
分享 故事 fenxiang gu shi
练习 口语 lianxi kou yu
检查 作业 jiancha zuo ye
下载 地图 xiazai di tu
收拾 书包 shoushi shu bao
提前 出发 tiqian chu fa""".splitlines():
        a,b,c,d,e = line.split()
        yield 'testLeft',d+e+'ba',b+'吧',a
        yield 'testFull',c+d+e,a+b,'我们'
        yield 'testMix',c+d[0]+e[0],a+b,'我们'
