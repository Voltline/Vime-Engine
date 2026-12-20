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

def trust():
    # Independent, paired controls. Swap at an internal boundary, never choose by output.
    for line in """预约 体检 yu yue ti jian
练习 书法 lian xi shu fa
挑选 礼物 tiao xuan li wu
复习 英语 fu xi ying yu
提前 排队 ti qian pai dui
查看 订单 cha kan ding dan
学习 绘画 xue xi hui hua
开始 录音 kai shi lu yin
安排 行程 an pai xing cheng
确认 时间 que ren shi jian
取消 订阅 qu xiao ding yue
分享 照片 fen xiang zhao pian
整理 书桌 zheng li shu zhuo
参加 聚会 can jia ju hui
收下 快递 shou xia kuai di
打开 冰箱 da kai bing xiang
制作 饼干 zhi zuo bing gan
预订 车票 yu ding che piao
联系 客服 lian xi ke fu
打印 作业 da yin zuo ye
提交 申请 ti jiao shen qing
购买 文具 gou mai wen ju
发送 文件 fa song wen jian
修理 单车 xiu li dan che
完成 任务 wan cheng ren wu
保存 草稿 bao cun cao gao
打扫 厨房 da sao chu fang
关闭 闹钟 guan bi nao zhong
加入 购物车 jia ru gou wu che
检查 自行车 jian cha zi xing che
清洗 咖啡机 qing xi ka fei ji
准备 三明治 zhun bei san ming zhi""".splitlines():
        a,b,*syl = line.split()
        keys = ''.join(syl)
        short = ''.join(s[0] for s in syl)
        mixed = ''.join(syl[:2])+short[2:]
        for tag,key in [('abbr',short),('hybrid',mixed),('normal',keys)]:
            yield tag,key,a+b,'请帮我'
            if tag != 'abbr':
                i = next(i for i in range(len(syl[0])-1,len(key)-1) if key[i]!=key[i+1])
                yield tag+'Slip',key[:i]+key[i+1]+key[i]+key[i+2:],a+b,'请帮我'

def abbreviation_edits():
    # Keep all distinct one-swap variants, including those forming other valid initials.
    for tag,keys,target,left in trust():
        if tag != 'abbr':
            continue
        for i in range(len(keys)-1):
            if keys[i]!=keys[i+1]:
                yield 'abbrSwap',keys[:i]+keys[i+1]+keys[i]+keys[i+2:],target,left
        for i in range(len(keys)):
            if i==0 or keys[i]!=keys[i-1]:
                yield 'abbrRepeat',keys[:i]+keys[i]+keys[i:],target,left

def repeat_controls():
    # Some valid expressions contain adjacent equal initials by design.
    for row in """mmkf 一起 磨磨咖啡
ddwc 晚点 等待晚餐
xxzl 放学后 学习资料
kkyy 周末 看看英语
jjwt 讨论一下 解决问题
zzjh 年末 制作计划
ttxq 午饭后 谈谈心情
ccms 旅行时 尝尝美食
mmdd 大家 慢慢等待
hhxx 今天 好好休息
xxbz 真心 谢谢帮助
bbjz 老师 帮帮家长
ssdy 晚上 搜索电影
ttyy 有空 听听音乐
sssg 饭后 试试水果
zzgg 周末 走走逛逛
dkwj 请 打开文件
fxyd 我想 分享阅读
kshy 准备 开始会议
jczj 旅行前 检查证件
clzp 正在 处理照片
cqmx 明天 出去买鞋
xghm 现在 修改号码
gbsj 记得 关闭手机
tyyp 请 体验样品
tjkm 接着 添加科目
qmyl 下午 去买饮料
jtdk 老师 今天代课
lxpk 每天 练习跑酷
gkgj 现在 观看歌剧
zyys 在家 注意饮食
psty 周末 爬山听雨""".splitlines():
        keys,left,goal=row.split()
        yield 'repeatClean' if any(a==b for a,b in zip(keys,keys[1:])) else 'newClean',keys,goal,left
        yield 'newRepeat',keys[:2]+keys[1:],goal,left
        yield 'newSwap',keys[1]+keys[0]+keys[2:] if keys[0]!=keys[1] else keys[:1]+keys[2]+keys[1]+keys[3:],goal,left

def blind():
    # Frozen before scoring. Only pinyin initials; repeat each possible key once.
    for line in """cclx 周五 出差旅行
txbg 明天 填写表格
dqzd 需要 读取字典
gmmp 提前 购买门票
jsjf 今天 计算积分
ckrq 请 查看日期
ydzw 记得 预订座位
tsyd 推荐 图书阅读
zbyc 下午 准备演出
lyjd 周末 旅游景点
qwcz 出门 前往车站
hssc 今天 红烧水产
tqlj 需要 提前了解
glsj 学习 管理时间
dqyx 尝试 读取音效
yqjb 我们 一起加班
ccdg 今天 尝尝蛋糕
xxjs 认真 学习技术
ddtz 在家 等待通知
mmld 我想 慢慢朗读
kkds 休息 看看电视
hhlx 我们 好好练习
zzsd 顺路 找找书店
jjsj 记得 记记时间
lltp 想要 浏览图片
fsxx 记得 发送信息
ssyg 回家 收拾衣柜
ttgs 想要 听听故事
rryd 提倡 人人运动
ppzp 在这里 拍拍照片
qqyp 帮我 取取样品
bbls 想要 帮帮老师""".splitlines():
        keys,left,goal=line.split()
        assert len(keys)==len(goal)
        yield 'blindClean',keys,goal,left
        for i in range(len(keys)):
            if not i or keys[i]!=keys[i-1]:
                yield 'blindRepeat',keys[:i]+keys[i:],goal,left
            if i and keys[i]!=keys[i-1]:
                yield 'blindSwap',keys[:i-1]+keys[i]+keys[i-1]+keys[i+1:],goal,left

def positive_probe():
    # Same left context as the first probe, different verbs and objects.
    for line in """qxdd 取消订单
jsfy 计算费用
dydz 打印地址
fswz 发送位置
tzsj 调整时间
gght 更改话题
xgmm 修改密码
ckye 查看余额
zlkp 整理卡片
yswj 压缩文件
jysy 检验声音
szzn 设置指南
tjdz 添加地址
ksbf 开始播放
xzsp 下载视频
bcwj 保存文件
qchc 清除缓存
dkdt 打开地图
gbcl 关闭窗帘
ddkc 等待开车
tqxd 提前下单
jlyd 记录要点
fyzj 翻译字句
qklb 清空列表
jctx 检查图像
lxls 联系老师
dbwj 打包文件
tjbg 提交报告
sjsj 收集数据
yysj 预约时间
jsgz 结束工作
bjzp 编辑照片""".splitlines():
        keys,goal=line.split()
        yield 'probeClean',keys,goal,'请帮我'
        for i in range(len(keys)):
            if not i or keys[i]!=keys[i-1]:
                yield 'probeRepeat',keys[:i]+keys[i:],goal,'请帮我'

def pauses():
    # Each row is a settled prefix, reset before lookup. Backspace revisits prior prefixes.
    for kind,keys,goal,left in blind():
        if kind=='blindClean':
            for index,suffix in enumerate(['','b','ba','b','']):
                yield 'pause'+str(index),keys+suffix,goal+('吧' if suffix else ''),left

def recovered():
    # All eight successful baseline correction decisions in the repeat stress set.
    rows = list(abbreviation_edits())
    for index in (49,96,116,117,129,130,185,187):
        yield rows[index]
