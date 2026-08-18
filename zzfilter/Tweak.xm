// ============================================================
//  ZZFilter —— 转转列表筛选助手（个人学习用途模板）
//
//  原理（不依赖转转内部类名的通用方案）：
//  1. 注入后向 keyWindow 加一个可拖动的悬浮球「筛」
//  2. 点开面板：型号 / 系统版本 / 内存 / 价格区间 / 系统版本上限
//  3. 「开始筛选」扫描当前列表页（UITableView/UICollectionView）
//     可见商品卡片上的文字，解析出 价格/型号/内存/系统 并过滤
//  4. 点击结果行 → 调用转转自己列表的 didSelect 代理方法，
//     让转转按它自己的逻辑 push 出详情页（等于替你点了一下）
//  5. 长按悬浮球 = 探针，dump 当前 VC/视图结构到
//     /var/mobile/zzfilter_dump.txt，方便后续做深度 hook
//
//  深度接入（可选）：用 FLEX / Frida 找到转转的数据模型类后，
//  把 ZZParseCell 换成直接读模型字段，结果更准。
// ============================================================

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#define ZZLog(fmt, ...) NSLog(@"[ZZFilter] " fmt, ##__VA_ARGS__)
#define ZZ_BTN_TAG 0x5A5A

#pragma mark - 基础工具

static UIWindow *ZZKeyWindow(void) {
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:UIWindowScene.class]) continue;
            for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                if (w.isKeyWindow) return w;
            }
        }
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    for (UIWindow *w in UIApplication.sharedApplication.windows) {
        if (w.isKeyWindow) return w;
    }
#pragma clang diagnostic pop
    return nil;
}

static UIViewController *ZZTopViewController(void) {
    UIViewController *vc = ZZKeyWindow().rootViewController;
    while (vc) {
        if (vc.presentedViewController) { vc = vc.presentedViewController; continue; }
        if ([vc isKindOfClass:UINavigationController.class]) {
            vc = [(UINavigationController *)vc visibleViewController]; continue;
        }
        if ([vc isKindOfClass:UITabBarController.class]) {
            vc = [(UITabBarController *)vc selectedViewController]; continue;
        }
        break;
    }
    return vc;
}

static NSString *ZZFirstMatch(NSString *pattern, NSString *text) {
    if (text.length == 0) return nil;
    NSRegularExpression *re =
        [NSRegularExpression regularExpressionWithPattern:pattern
                                                  options:NSRegularExpressionCaseInsensitive
                                                    error:nil];
    NSTextCheckingResult *m = [re firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
    return m ? [text substringWithRange:m.range] : nil;
}

static NSString *ZZDigitsOnly(NSString *s) {
    NSCharacterSet *keep = [NSCharacterSet characterSetWithCharactersInString:@"0123456789."];
    return [[s componentsSeparatedByCharactersInSet:keep.invertedSet] componentsJoinedByString:@""];
}

#pragma mark - 数据模型

@interface ZZPhoneInfo : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *model;    // 解析出的机型，如 iPhone 15 Pro
@property (nonatomic, copy) NSString *storage;  // 128G / 1TB
@property (nonatomic, copy) NSString *system;   // iOS 17
@property (nonatomic, assign) double price;
@property (nonatomic, weak)   UIView *sourceListView; // 来源 UITableView/UICollectionView
@property (nonatomic, copy) NSIndexPath *indexPath;
@end
@implementation ZZPhoneInfo @end

#pragma mark - 筛选条件

@interface ZZFilterCriteria : NSObject
@property (nonatomic, copy) NSString *model;     // 空 = 不限
@property (nonatomic, copy) NSString *storage;   // 空 = 不限
@property (nonatomic, copy) NSString *systemMin; // 空 = 不限
@property (nonatomic, copy) NSString *systemMax; // 空 = 不限
@property (nonatomic, assign) double minPrice;   // 0 = 不限
@property (nonatomic, assign) double maxPrice;   // 0 = 不限
+ (instancetype)shared;
- (void)reset;
- (BOOL)matchInfo:(ZZPhoneInfo *)info;
@end

@implementation ZZFilterCriteria
+ (instancetype)shared {
    static ZZFilterCriteria *c; static dispatch_once_t t;
    dispatch_once(&t, ^{ c = [ZZFilterCriteria new]; });
    return c;
}
- (void)reset {
    self.model = self.storage = self.systemMin = self.systemMax = nil;
    self.minPrice = self.maxPrice = 0;
}
static NSInteger ZZSystemMajor(NSString *s) {
    return [[s stringByReplacingOccurrencesOfString:@"iOS" withString:@""] integerValue];
}
- (BOOL)matchInfo:(ZZPhoneInfo *)info {
    if (self.model.length && ![info.title containsString:self.model]) return NO;
    if (self.storage.length && info.storage.length &&
        ![info.storage isEqualToString:self.storage]) return NO;
    if (self.minPrice > 0 && info.price > 0 && info.price < self.minPrice) return NO;
    if (self.maxPrice > 0 && info.price > self.maxPrice) return NO;
    if (info.system.length) {
        NSInteger cur = ZZSystemMajor(info.system);
        if (self.systemMin.length && cur < ZZSystemMajor(self.systemMin)) return NO;
        if (self.systemMax.length && cur > ZZSystemMajor(self.systemMax)) return NO;
    }
    return YES;
}
@end

#pragma mark - 卡片解析

static void ZZGatherText(UIView *view, NSMutableString *out) {
    for (UIView *sub in view.subviews) {
        if ([sub isKindOfClass:UILabel.class]) {
            NSString *t = [(UILabel *)sub text];
            if (t.length) { [out appendString:t]; [out appendString:@" "]; }
        } else if ([sub isKindOfClass:UIButton.class]) {
            NSString *t = [(UIButton *)sub currentTitle];
            if (t.length) { [out appendString:t]; [out appendString:@" "]; }
        }
        ZZGatherText(sub, out);
    }
}

static ZZPhoneInfo *ZZParseCell(UIView *cell) {
    NSMutableString *text = [NSMutableString string];
    ZZGatherText(cell, text);
    if (text.length < 4) return nil;

    NSString *priceStr = ZZFirstMatch(@"[¥￥]\\s*[0-9]+(?:\\.[0-9]+)?", text);
    if (!priceStr) return nil; // 没价格的大概率不是商品卡片，跳过

    ZZPhoneInfo *info = [ZZPhoneInfo new];
    info.title = [text stringByTrimmingCharactersInSet:
                  NSCharacterSet.whitespaceAndNewlineCharacterSet];
    info.price = [ZZDigitsOnly(priceStr) doubleValue];

    NSString *model = ZZFirstMatch(@"iPhone\\s*\\d{2}(\\s*(Pro\\s*Max|Pro|Plus|mini))?", text);
    if (model) info.model = [model stringByReplacingOccurrencesOfString:@"  " withString:@" "];

    NSString *storage = ZZFirstMatch(@"\\d{2,4}\\s*(GB|G|TB)", text);
    if (storage) info.storage = [storage stringByReplacingOccurrencesOfString:@" " withString:@""];

    NSString *system = ZZFirstMatch(@"iOS\\s*\\d{2}(\\.\\d+)?", text);
    if (system) info.system = [system stringByReplacingOccurrencesOfString:@" " withString:@""];

    return info;
}

// 扫描列表（excludeView 用于排除我们自己的面板，避免解析到自己的结果）
static void ZZScanListView(UIView *list, NSMutableArray<ZZPhoneInfo *> *out) {
    if ([list isKindOfClass:UITableView.class]) {
        UITableView *tv = (UITableView *)list;
        for (UITableViewCell *cell in tv.visibleCells) {
            ZZPhoneInfo *info = ZZParseCell(cell);
            if (info) {
                info.sourceListView = tv;
                info.indexPath = [tv indexPathForCell:cell];
                [out addObject:info];
            }
        }
    } else if ([list isKindOfClass:UICollectionView.class]) {
        UICollectionView *cv = (UICollectionView *)list;
        for (UICollectionViewCell *cell in cv.visibleCells) {
            ZZPhoneInfo *info = ZZParseCell(cell);
            if (info) {
                info.sourceListView = cv;
                info.indexPath = [cv indexPathForCell:cell];
                [out addObject:info];
            }
        }
    }
}

static void ZZScanViewForLists(UIView *view, UIView *exclude, NSMutableArray<ZZPhoneInfo *> *out) {
    if (!view || view.tag == ZZ_BTN_TAG || (exclude && [view isDescendantOfView:exclude])) return;
    if ([view isKindOfClass:UITableView.class] || [view isKindOfClass:UICollectionView.class]) {
        ZZScanListView(view, out);
    }
    for (UIView *sub in view.subviews) ZZScanViewForLists(sub, exclude, out);
}

static UIScrollView *ZZFirstListScrollView(UIView *view, UIView *exclude) {
    if (!view || view.tag == ZZ_BTN_TAG || (exclude && [view isDescendantOfView:exclude])) return nil;
    if ([view isKindOfClass:UITableView.class] || [view isKindOfClass:UICollectionView.class]) {
        return (UIScrollView *)view;
    }
    for (UIView *sub in view.subviews) {
        UIScrollView *r = ZZFirstListScrollView(sub, exclude);
        if (r) return r;
    }
    return nil;
}

// 触发转转自己的点击逻辑 → 它自己 push 详情页
static void ZZOpenDetail(ZZPhoneInfo *info) {
    UIView *list = info.sourceListView;
    NSIndexPath *ip = info.indexPath;
    if (!list || !ip) return;

    if ([list isKindOfClass:UITableView.class]) {
        UITableView *tv = (UITableView *)list;
        [tv scrollToRowAtIndexPath:ip atScrollPosition:UITableViewScrollPositionMiddle animated:NO];
        id d = tv.delegate;
        if ([d respondsToSelector:@selector(tableView:didSelectRowAtIndexPath:)]) {
            [d tableView:tv didSelectRowAtIndexPath:ip];
        }
    } else if ([list isKindOfClass:UICollectionView.class]) {
        UICollectionView *cv = (UICollectionView *)list;
        [cv scrollToItemAtIndexPath:ip atScrollPosition:UICollectionViewScrollPositionCenteredVertically animated:NO];
        id d = cv.delegate;
        if ([d respondsToSelector:@selector(collectionView:didSelectItemAtIndexPath:)]) {
            [d collectionView:cv didSelectItemAtIndexPath:ip];
        }
    }
}

#pragma mark - 探针（长按悬浮球）

static void ZZDumpView(UIView *v, NSInteger depth, NSMutableString *out, NSInteger *lines) {
    if (*lines > 400 || depth > 5) return;
    for (UIView *sub in v.subviews) {
        [out appendFormat:@"%*s<%@ frame=%@>\n", (int)depth * 2, "",
         NSStringFromClass(sub.class), NSStringFromCGRect(sub.frame)];
        (*lines)++;
        ZZDumpView(sub, depth + 1, out, lines);
    }
}

static void ZZProbeDump(void) {
    NSMutableString *out = [NSMutableString string];
    UIViewController *top = ZZTopViewController();
    [out appendFormat:@"=== TopVC: %@ ===\n", NSStringFromClass(top.class)];
    UIViewController *p = top.parentViewController;
    while (p) {
        [out appendFormat:@"parent: %@\n", NSStringFromClass(p.class)];
        p = p.parentViewController;
    }
    [out appendString:@"=== Views ===\n"];
    NSInteger lines = 0;
    ZZDumpView(ZZKeyWindow(), 0, out, &lines);

    NSString *path = @"/var/mobile/zzfilter_dump.txt";
    [out writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    ZZLog(@"probe dump -> %@", path);

    NSString *excerpt = out.length > 1500 ? [out substringToIndex:1500] : out;
    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:@"探针结果"
                                            message:[NSString stringWithFormat:
                                                     @"已写入 %@\n\n%@…", path, excerpt]
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [ZZTopViewController() presentViewController:alert animated:YES completion:nil];
}

#pragma mark - 筛选面板

static NSArray<NSString *> *ZZModelOptions(void) {
    return @[@"不限", @"iPhone 16 Pro Max", @"iPhone 16 Pro", @"iPhone 16 Plus", @"iPhone 16",
             @"iPhone 15 Pro Max", @"iPhone 15 Pro", @"iPhone 15 Plus", @"iPhone 15",
             @"iPhone 14 Pro Max", @"iPhone 14 Pro", @"iPhone 14 Plus", @"iPhone 14",
             @"iPhone 13 Pro Max", @"iPhone 13 Pro", @"iPhone 13", @"iPhone 13 mini",
             @"iPhone 12 Pro Max", @"iPhone 12 Pro", @"iPhone 12", @"iPhone 12 mini",
             @"iPhone 11 Pro Max", @"iPhone 11 Pro", @"iPhone 11"];
}
static NSArray<NSString *> *ZZSystemOptions(void) {
    return @[@"不限", @"iOS 18", @"iOS 17", @"iOS 16", @"iOS 15", @"iOS 14"];
}
static NSArray<NSString *> *ZZStorageOptions(void) {
    return @[@"不限", @"64G", @"128G", @"256G", @"512G", @"1TB"];
}

@interface ZZFilterPanelController : UIViewController
    <UIPickerViewDataSource, UIPickerViewDelegate, UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UIPickerView *picker;
@property (nonatomic, strong) UITextField *minField;
@property (nonatomic, strong) UITextField *maxField;
@property (nonatomic, strong) UITableView *table;
@property (nonatomic, strong) UILabel *countLabel;
@property (nonatomic, strong) NSMutableArray<ZZPhoneInfo *> *filtered;
@end

@implementation ZZFilterPanelController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0 alpha:0.35];
    self.filtered = [NSMutableArray array];

    UITapGestureRecognizer *bgTap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onBackgroundTap:)];
    [self.view addGestureRecognizer:bgTap];

    CGFloat W = CGRectGetWidth(self.view.bounds);
    CGFloat H = CGRectGetHeight(self.view.bounds);
    CGFloat cardH = MIN(640, H - 60);
    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(10, H - cardH - 10, W - 20, cardH)];
    card.backgroundColor = UIColor.whiteColor;
    card.layer.cornerRadius = 16;
    card.autoresizingMask = UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleWidth;
    [self.view addSubview:card];

    CGFloat cw = CGRectGetWidth(card.bounds);

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(16, 12, cw - 90, 24)];
    title.text = @"转转筛选助手";
    title.font = [UIFont boldSystemFontOfSize:18];
    [card addSubview:title];

    UILabel *hint = [[UILabel alloc] initWithFrame:CGRectMake(16, 36, cw - 90, 16)];
    hint.text = @"先停在转转的商品列表页，再点「开始筛选」";
    hint.font = [UIFont systemFontOfSize:12];
    hint.textColor = UIColor.grayColor;
    [card addSubview:hint];

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    close.frame = CGRectMake(cw - 52, 8, 40, 36);
    [close setTitle:@"✕" forState:UIControlStateNormal];
    close.titleLabel.font = [UIFont systemFontOfSize:20];
    [close addTarget:self action:@selector(onClose) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:close];

    // 列标题
    NSArray *colTitles = @[@"型号", @"系统 ≥", @"内存", @"系统 ≤"];
    CGFloat colW = (cw - 16) / 4.0;
    for (NSInteger i = 0; i < 4; i++) {
        UILabel *col = [[UILabel alloc] initWithFrame:CGRectMake(8 + colW * i, 52, colW, 14)];
        col.text = colTitles[i];
        col.font = [UIFont systemFontOfSize:11];
        col.textColor = [UIColor colorWithRed:0.18 green:0.42 blue:0.94 alpha:1];
        col.textAlignment = NSTextAlignmentCenter;
        [card addSubview:col];
    }

    // 四列滚轮：型号 / 系统版本下限 / 内存 / 系统版本上限
    self.picker = [[UIPickerView alloc] initWithFrame:CGRectMake(8, 66, cw - 16, 108)];
    self.picker.dataSource = self;
    self.picker.delegate = self;
    [card addSubview:self.picker];

    // 价格区间
    UILabel *priceLabel = [[UILabel alloc] initWithFrame:CGRectMake(16, 182, 44, 32)];
    priceLabel.text = @"价格";
    priceLabel.font = [UIFont systemFontOfSize:14];
    [card addSubview:priceLabel];

    self.minField = [[UITextField alloc] initWithFrame:CGRectMake(64, 182, 90, 32)];
    self.minField.placeholder = @"最低价";
    self.minField.borderStyle = UITextBorderStyleRoundedRect;
    self.minField.keyboardType = UIKeyboardTypeDecimalPad;
    [card addSubview:self.minField];

    UILabel *tilde = [[UILabel alloc] initWithFrame:CGRectMake(158, 182, 20, 32)];
    tilde.text = @"~";
    tilde.textAlignment = NSTextAlignmentCenter;
    [card addSubview:tilde];

    self.maxField = [[UITextField alloc] initWithFrame:CGRectMake(180, 182, 90, 32)];
    self.maxField.placeholder = @"最高价";
    self.maxField.borderStyle = UITextBorderStyleRoundedRect;
    self.maxField.keyboardType = UIKeyboardTypeDecimalPad;
    [card addSubview:self.maxField];

    // 按钮行
    UIButton *search = [UIButton buttonWithType:UIButtonTypeSystem];
    search.frame = CGRectMake(16, 226, cw / 2 - 24, 40);
    search.backgroundColor = [UIColor colorWithRed:0.18 green:0.42 blue:0.94 alpha:1];
    [search setTitle:@"🔍 开始筛选" forState:UIControlStateNormal];
    [search setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    search.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    search.layer.cornerRadius = 8;
    [search addTarget:self action:@selector(onSearch) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:search];

    UIButton *reset = [UIButton buttonWithType:UIButtonTypeSystem];
    reset.frame = CGRectMake(cw / 2 + 8, 226, cw / 4 - 16, 40);
    reset.backgroundColor = [UIColor colorWithWhite:0.93 alpha:1];
    [reset setTitle:@"重置" forState:UIControlStateNormal];
    reset.layer.cornerRadius = 8;
    [reset addTarget:self action:@selector(onReset) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:reset];

    UIButton *more = [UIButton buttonWithType:UIButtonTypeSystem];
    more.frame = CGRectMake(cw * 0.75 + 2, 226, cw / 4 - 18, 40);
    more.backgroundColor = [UIColor colorWithWhite:0.93 alpha:1];
    [more setTitle:@"加载更多" forState:UIControlStateNormal];
    more.layer.cornerRadius = 8;
    [more addTarget:self action:@selector(onLoadMore) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:more];

    self.countLabel = [[UILabel alloc] initWithFrame:CGRectMake(16, 274, cw - 32, 18)];
    self.countLabel.font = [UIFont systemFontOfSize:13];
    self.countLabel.textColor = UIColor.grayColor;
    self.countLabel.text = @"未筛选";
    [card addSubview:self.countLabel];

    self.table = [[UITableView alloc] initWithFrame:
                  CGRectMake(8, 296, cw - 16, cardH - 296 - 10) style:UITableViewStylePlain];
    self.table.dataSource = self;
    self.table.delegate = self;
    self.table.rowHeight = 54;
    self.table.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [card addSubview:self.table];
}

#pragma mark 面板动作

- (void)onBackgroundTap:(UITapGestureRecognizer *)g {
    CGPoint p = [g locationInView:self.view];
    UIView *card = self.view.subviews.lastObject;
    if (!CGRectContainsPoint(card.frame, p)) [self onClose];
}
- (void)onClose { [self dismissViewControllerAnimated:YES completion:nil]; }

- (void)readPickerToCriteria {
    ZZFilterCriteria *c = ZZFilterCriteria.shared;
    NSArray *models = ZZModelOptions();
    NSArray *systems = ZZSystemOptions();
    NSArray *storages = ZZStorageOptions();

    NSString *model = models[[self.picker selectedRowInComponent:0]];
    NSString *sysMin = systems[[self.picker selectedRowInComponent:1]];
    NSString *storage = storages[[self.picker selectedRowInComponent:2]];
    NSString *sysMax = systems[[self.picker selectedRowInComponent:3]];

    c.model = [model isEqualToString:@"不限"] ? nil : model;
    c.systemMin = [sysMin isEqualToString:@"不限"] ? nil : sysMin;
    c.storage = [storage isEqualToString:@"不限"] ? nil : storage;
    c.systemMax = [sysMax isEqualToString:@"不限"] ? nil : sysMax;
    c.minPrice = self.minField.text.doubleValue;
    c.maxPrice = self.maxField.text.doubleValue;
}

- (void)onSearch {
    [self.view endEditing:YES];
    [self readPickerToCriteria];

    NSMutableArray<ZZPhoneInfo *> *all = [NSMutableArray array];
    ZZScanViewForLists(ZZKeyWindow(), self.view, all);

    [self.filtered removeAllObjects];
    for (ZZPhoneInfo *info in all) {
        if ([ZZFilterCriteria.shared matchInfo:info]) [self.filtered addObject:info];
    }
    [self.table reloadData];
    self.countLabel.text = [NSString stringWithFormat:
        @"本页扫描到 %lu 件商品，符合条件 %lu 件（更多请点「加载更多」后再筛选）",
        (unsigned long)all.count, (unsigned long)self.filtered.count];
}

- (void)onReset {
    [ZZFilterCriteria.shared reset];
    self.minField.text = self.maxField.text = @"";
    for (NSInteger i = 0; i < 4; i++) [self.picker selectRow:0 inComponent:i animated:NO];
    [self.filtered removeAllObjects];
    [self.table reloadData];
    self.countLabel.text = @"已重置";
}

- (void)onLoadMore {
    UIScrollView *sv = ZZFirstListScrollView(ZZKeyWindow(), self.view);
    if (!sv) { self.countLabel.text = @"没找到列表，请先回到转转商品列表页"; return; }
    CGFloat maxY = MAX(0, sv.contentSize.height - CGRectGetHeight(sv.bounds));
    [sv setContentOffset:CGPointMake(0, maxY) animated:YES];
    self.countLabel.text = @"已滚动加载更多，等列表刷新后再点「开始筛选」";
}

#pragma mark UIPickerView

- (NSInteger)numberOfComponentsInPickerView:(UIPickerView *)pickerView { return 4; }
- (NSInteger)pickerView:(UIPickerView *)pickerView numberOfRowsInComponent:(NSInteger)component {
    switch (component) {
        case 0: return ZZModelOptions().count;
        case 1: return ZZSystemOptions().count;
        case 2: return ZZStorageOptions().count;
        default: return ZZSystemOptions().count;
    }
}
- (NSString *)pickerView:(UIPickerView *)pickerView titleForRow:(NSInteger)row
            forComponent:(NSInteger)component {
    switch (component) {
        case 0: return ZZModelOptions()[row];
        case 1: return ZZSystemOptions()[row];
        case 2: return ZZStorageOptions()[row];
        default: return ZZSystemOptions()[row];
    }
}
- (UIView *)pickerView:(UIPickerView *)pickerView viewForRow:(NSInteger)row
          forComponent:(NSInteger)component reusingView:(UIView *)view {
    UILabel *label = (UILabel *)view ?: [[UILabel alloc] init];
    label.font = [UIFont systemFontOfSize:13];
    label.textAlignment = NSTextAlignmentCenter;
    label.text = [self pickerView:pickerView titleForRow:row forComponent:component];
    return label;
}

#pragma mark UITableView

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.filtered.count;
}
- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"c"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                             reuseIdentifier:@"c"];
    ZZPhoneInfo *info = self.filtered[indexPath.row];
    cell.textLabel.text = info.title.length > 40 ? [info.title substringToIndex:40] : info.title;
    cell.textLabel.font = [UIFont systemFontOfSize:13];
    cell.textLabel.numberOfLines = 1;

    NSMutableString *sub = [NSMutableString stringWithFormat:@"¥%.0f", info.price];
    if (info.model.length) [sub appendFormat:@" · %@", info.model];
    if (info.storage.length) [sub appendFormat:@" · %@", info.storage];
    if (info.system.length) [sub appendFormat:@" · %@", info.system];
    cell.detailTextLabel.text = sub;
    cell.detailTextLabel.font = [UIFont systemFontOfSize:12];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    ZZPhoneInfo *info = self.filtered[indexPath.row];
    [self dismissViewControllerAnimated:YES completion:^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            ZZOpenDetail(info); // 让转转自己跳详情
        });
    }];
}
@end

#pragma mark - 悬浮球

@interface ZZFloatingButton : UIButton
@end

@implementation ZZFloatingButton
- (instancetype)initWithFrame:(CGRect)frame {
    if (self = [super initWithFrame:frame]) {
        self.backgroundColor = [UIColor colorWithRed:0.18 green:0.42 blue:0.94 alpha:0.92];
        [self setTitle:@"筛" forState:UIControlStateNormal];
        [self setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        self.titleLabel.font = [UIFont boldSystemFontOfSize:20];
        self.layer.cornerRadius = CGRectGetWidth(frame) / 2.0;
        self.layer.shadowColor = UIColor.blackColor.CGColor;
        self.layer.shadowOpacity = 0.3;
        self.layer.shadowRadius = 6;
        self.layer.shadowOffset = CGSizeMake(0, 3);

        [self addTarget:self action:@selector(onTap) forControlEvents:UIControlEventTouchUpInside];

        UIPanGestureRecognizer *pan =
            [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onPan:)];
        [self addGestureRecognizer:pan];

        UILongPressGestureRecognizer *lp =
            [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(onLongPress:)];
        lp.minimumPressDuration = 1.0;
        [self addGestureRecognizer:lp];
    }
    return self;
}

- (void)onTap {
    ZZFilterPanelController *vc = [ZZFilterPanelController new];
    vc.modalPresentationStyle = UIModalPresentationOverFullScreen;
    [ZZTopViewController() presentViewController:vc animated:YES completion:nil];
}

- (void)onPan:(UIPanGestureRecognizer *)g {
    UIView *sv = self.superview;
    CGPoint t = [g translationInView:sv];
    CGFloat nx = self.center.x + t.x;
    CGFloat ny = self.center.y + t.y;
    nx = MIN(MAX(nx, 30), CGRectGetWidth(sv.bounds) - 30);
    ny = MIN(MAX(ny, 60), CGRectGetHeight(sv.bounds) - 30);
    self.center = CGPointMake(nx, ny);
    [g setTranslation:CGPointZero inView:sv];
}

- (void)onLongPress:(UILongPressGestureRecognizer *)g {
    if (g.state == UIGestureRecognizerStateBegan) ZZProbeDump();
}
@end

static void ZZTryInstallButton(void) {
    UIWindow *win = ZZKeyWindow();
    if (!win || [win viewWithTag:ZZ_BTN_TAG]) return;
    ZZFloatingButton *btn =
        [[ZZFloatingButton alloc] initWithFrame:CGRectMake(CGRectGetWidth(win.bounds) - 66, 220, 52, 52)];
    btn.tag = ZZ_BTN_TAG;
    [win addSubview:btn];
    ZZLog(@"floating button installed");
}

#pragma mark - Hook 入口

%hook UIWindow
- (void)makeKeyAndVisible {
    %orig;
    // 延迟多次尝试，兼容 Scene 生命周期
    for (int i = 1; i <= 3; i++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(i * 1.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            ZZTryInstallButton();
        });
    }
}
%end

%ctor {
    ZZLog(@"loaded into %@", NSBundle.mainBundle.bundleIdentifier);
}
