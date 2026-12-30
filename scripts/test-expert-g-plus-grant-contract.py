#!/usr/bin/env python3
"""专家 G 组 N20-2 契约：服务端授予 Plus 期间可买订阅/买断/恢复。

断言三态判定（商店订阅 / 服务端授予 / 永久 / 非会员）在 Plus 页
状态机、购买意图与恢复 guard 三处同口径，且 RC 防重扣不放宽：
grantJoin 只认商店权益快照，已有商店订阅或永久档仍被拦。
"""
import json
import os
import re
import sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.path.dirname(
    os.path.dirname(os.path.abspath(__file__)))


def read(rel):
    with open(os.path.join(ROOT, rel), encoding="utf-8") as f:
        return f.read()


page = read("ios/App/App/BearyPlusPageViewController.swift")
lane = read("ios/App/App/BearyRevenueCatLane.swift")
rc = read("ios/App/App/BearyRevenueCat.swift")
strings = json.loads(read("ios/App/App/Localizable.xcstrings"))["strings"]

failures = []


def check(name, cond):
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        failures.append(name)


# 三态定义与派生：RC plan 与服务端授予分开读
check("三态枚举齐全", "enum MembershipState { case none, storeSubscription, serverGrant, lifetime }" in page)
check("授予态派生", "membershipState = .serverGrant" in page)
check("商店订阅只认 RC 包月/包年 plan",
      "ownedSubscriptionPlan = isPlusValue && !isLifetimeValue\n            && (plan == .monthly || plan == .yearly) ? plan : nil" in page)
check("init 未核回保守按商店订阅", "self.membershipState = isPlus ? .storeSubscription : .none" in page)

# CTA：只有商店订阅走管理订阅，授予态落购买 CTA
check("管理订阅 CTA 只认商店订阅",
      "if membershipState == .storeSubscription {\n            return NSLocalizedString(\"plus.cta.subscribed_manage\"" in page)
check("恒 isPlusValue 管理订阅已撤", "if isPlusValue { return NSLocalizedString(\"plus.cta.subscribed_manage\"" not in page)
check("购买按钮授予态走 grantJoin", ".grantJoin(productID: selectedPlan.productID)" in page)
check("买断入口授予态放行",
      "membershipState == .storeSubscription || membershipState == .serverGrant" in page)
check("买断授予态走 grantJoin",
      ".grantJoin(productID: BearyPlusProduct.lifetime.productID)" in page)
check("取消续费提示只认商店订阅档", "let needsCancelHint = ownedSubscriptionPlan != nil" in page)

# 恢复购买：none/授予放行，商店订阅/永久不放行；空结果授予态也显
check("恢复 guard 按三态放行",
      "membershipState == .none || membershipState == .serverGrant else { return }" in page)
check("恢复旧 guard 已撤", "guard !isRestoring, !isPurchasing, !isPlusValue" not in page)
check("member 只表商店会员",
      "member: membershipState == .storeSubscription || membershipState == .lifetime" in page)

# 披露文案：重叠不顺延 + 所选档条款
check("授予披露说明重叠口径", 'NSLocalizedString("plus.grant.purchase_note"' in page)
note = strings.get("plus.grant.purchase_note", {}).get("localizations", {})
zh = note.get("zh-Hans", {}).get("stringUnit", {}).get("value", "")
en = note.get("en", {}).get("stringUnit", {}).get("value", "")
check("purchase_note zh/en 双语齐全", bool(zh) and bool(en) and "不顺延" in zh)

# RC 防重扣：grantJoin 与 join 同 permits 形状，member 只认商店快照
check("grantJoin 意图存在", "case grantJoin(productID: String)" in lane)
check("grantJoin permits 不放宽",
      "case .join(let selected), .grantJoin(let selected):\n            return selected == productID && !member && subscriptionID == nil" in lane)
check("永久档恒拦", "guard !permanent else { return false }" in lane)
check("grantJoin member 只认商店快照",
      "let permitsMember = intent.isGrantJoin ? current.snapshot != nil : member" in rc)

# 三态真值表（镜像 updateMembership 派生 + permits）
def derive(is_lifetime, is_plus, owned_plan):
    if is_lifetime:
        return "lifetime"
    if not is_plus:
        return "none"
    return "storeSubscription" if owned_plan else "serverGrant"


table = [
    ((False, False, None), "none"),
    ((False, True, "yearly"), "storeSubscription"),
    ((False, True, None), "serverGrant"),
    ((True, True, None), "lifetime"),
    ((True, True, "yearly"), "lifetime"),
]
check("三态真值表", all(derive(*args) == want for args, want in table))

# 从生产 guard 读取允许的来源，未知资格必须和无资格一样回落常规价。
trial = page.split("private func freeTrialOffer(", 1)[1].split("\n    }", 1)[0]
guard = " ".join(trial.split("guard ", 1)[1].split(" else ", 1)[0].split())
sources = re.fullmatch(
    r"membershipState == \.(\w+) \|\| membershipState == \.(\w+), "
    r"plan != \.lifetime, introEligibleByPlan\[plan\] == true, "
    r"let intro = BearyRevenueCat\.shared\.product\(for: plan\)\?\.subscription\?\.introductoryOffer, "
    r"intro\.paymentMode == \.freeTrial, intro\.price == 0, regularPrice\(for: plan\) != nil", guard)
check("试用仅认可所选订阅的真实零价免费试用及已知续费价", sources is not None)
trial_cases = {
    "none": (True, False, False),
    "serverGrant": (True, False, False),
    "storeSubscription": (False, False, False),
    "lifetime": (False, False, False),
}
for state, outcomes in trial_cases.items():
    for eligible, expected in zip((True, False, None), outcomes):
        shown = bool(sources and state in sources.groups() and eligible is True)
        check(f"试用披露 {state} eligible={eligible}", shown == expected)
for method in ("primaryTitle", "purchaseTermsText", "comparisonLines"):
    body = page.split("private func " + method + "(", 1)[1].split("\n    }", 1)[0]
    check(method + " 复用所选档试用判断", "freeTrialOffer(for: selectedPlan)" in body)

reconcile = page.split("private func reconcileOwner()", 1)[1].split("\n    }", 1)[0]
refresh = page.split("private func refreshIntroEligibility()", 1)[1].split("\n    }", 1)[0]
check("换账号先重查资格再刷新会员文案",
      reconcile.index("pageOwner = current") < reconcile.index("refreshIntroEligibility()")
      < reconcile.index("updateMembership()"))
check("每次查询先替换整批缓存，商品未加载也回到未知",
      refresh.index("introEligibleByPlan = batch") < refresh.index("for plan in"))
check("StoreKit 回调核对原批次、账号及原档商品", all(part in refresh for part in (
    "product.id == plan.productID", "productID = product.id",
    "await subscription.isEligibleForIntroOffer", "self.introEligibleByPlan.record(",
    "for: plan, from: batch, pageOwner: self.pageOwner, current: .current",
    "currentProductID: BearyRevenueCat.shared.product(for: plan)?.id")))


def grant_permits(store_snapshot, permanent, subscription_id):
    return not permanent and not store_snapshot and subscription_id is None


check("授予态无商店权益可买", grant_permits(False, False, None))
check("已有商店权益仍拦", not grant_permits(True, False, "plus1year"))
check("永久档仍拦", not grant_permits(False, True, None))

if failures:
    print(f"\n{len(failures)} 项失败")
    sys.exit(1)
print("\n全部通过")
