// SnoopDecrypt — jailbreak app to decrypt your installed App Store apps to IPAs.
// UIKit, no storyboards. The decryption itself lives in src/sd_engine.c.

#import <UIKit/UIKit.h>
#import "../src/sd_engine.h"

static UIColor *SDAccent(void) { return [UIColor colorWithRed:0.42 green:0.88 blue:0.72 alpha:1]; }

#pragma mark - Model

@interface SDApp : NSObject
@property (nonatomic, copy) NSString *name, *bundleID, *version, *path;
@property (nonatomic, strong) UIImage *icon;
@end
@implementation SDApp
@end

static UIImage *SDLoadIcon(NSString *appPath, NSDictionary *info) {
    NSBundle *bundle = [NSBundle bundleWithPath:appPath];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSDictionary *primary = info[@"CFBundleIcons"][@"CFBundlePrimaryIcon"];
    if ([primary[@"CFBundleIconFiles"] isKindOfClass:[NSArray class]]) {
        [names addObjectsFromArray:[[primary[@"CFBundleIconFiles"] reverseObjectEnumerator] allObjects]];
    }
    if ([primary[@"CFBundleIconName"] isKindOfClass:[NSString class]]) [names addObject:primary[@"CFBundleIconName"]];
    if ([info[@"CFBundleIconFiles"] isKindOfClass:[NSArray class]]) [names addObjectsFromArray:info[@"CFBundleIconFiles"]];
    if ([info[@"CFBundleIconFile"] isKindOfClass:[NSString class]]) [names addObject:info[@"CFBundleIconFile"]];
    for (NSString *n in names) {
        UIImage *img = [UIImage imageNamed:n inBundle:bundle compatibleWithTraitCollection:nil];
        if (img) return img;
        for (NSString *suffix in @[@"@3x.png", @"@2x.png", @".png"]) {
            img = [UIImage imageWithContentsOfFile:[appPath stringByAppendingPathComponent:[n stringByAppendingString:suffix]]];
            if (img) return img;
        }
    }
    return nil;
}

static NSArray<SDApp *> *SDScanApps(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray<SDApp *> *apps = [NSMutableArray array];
    NSString *root = @SD_BUNDLE_ROOT;
    for (NSString *uuid in [fm contentsOfDirectoryAtPath:root error:nil]) {
        NSString *dir = [root stringByAppendingPathComponent:uuid];
        for (NSString *item in [fm contentsOfDirectoryAtPath:dir error:nil]) {
            if (![item.pathExtension isEqualToString:@"app"]) continue;
            NSString *path = [dir stringByAppendingPathComponent:item];
            NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[path stringByAppendingPathComponent:@"Info.plist"]];
            if (!info) continue;
            SDApp *a = [SDApp new];
            a.path = path;
            a.bundleID = info[@"CFBundleIdentifier"] ?: @"?";
            a.name = info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"] ?: item.stringByDeletingPathExtension;
            a.version = info[@"CFBundleShortVersionString"] ?: @"?";
            a.icon = SDLoadIcon(path, info);
            [apps addObject:a];
        }
    }
    [apps sortUsingComparator:^NSComparisonResult(SDApp *x, SDApp *y) {
        return [x.name localizedCaseInsensitiveCompare:y.name];
    }];
    return apps;
}

static UIImage *SDRoundedIcon(UIImage *img, CGFloat size) {
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(size, size)];
    return [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGRect rect = CGRectMake(0, 0, size, size);
        [[UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:size * 0.225] addClip];
        if (img) [img drawInRect:rect];
        else {
            [[UIColor colorWithWhite:0.2 alpha:1] setFill];
            UIRectFill(rect);
        }
    }];
}

static NSString *SDFileSize(unsigned long long bytes) {
    return [NSByteCountFormatter stringFromByteCount:(long long)bytes countStyle:NSByteCountFormatterCountStyleFile];
}

static void SDShare(UIViewController *from, NSURL *file, UIView *source) {
    UIActivityViewController *a = [[UIActivityViewController alloc] initWithActivityItems:@[file] applicationActivities:nil];
    a.popoverPresentationController.sourceView = source ?: from.view;
    [from presentViewController:a animated:YES completion:nil];
}

#pragma mark - Decrypt screen

@interface SDDecryptVC : UIViewController
@property (nonatomic, strong) SDApp *app;
@property (nonatomic, strong) UIButton *decryptButton, *shareButton;
@property (nonatomic, strong) UISwitch *compressSwitch;
@property (nonatomic, strong) UIProgressView *progressBar;
@property (nonatomic, strong) UILabel *phaseLabel;
@property (nonatomic, strong) UITextView *logView;
@property (nonatomic, strong) NSMutableString *log;
@property (nonatomic, copy) NSString *ipaPath;
- (void)appendLog:(NSString *)line error:(BOOL)isError;
- (void)showPhase:(int)phase done:(int)done total:(int)total;
@end

static BOOL sdBusy = NO;

static void SDLogCallback(void *ctx, int isError, const char *line) {
    NSString *s = [NSString stringWithUTF8String:line] ?: @"";
    SDDecryptVC *vc = (__bridge SDDecryptVC *)ctx;
    dispatch_async(dispatch_get_main_queue(), ^{
        [vc appendLog:s error:isError];
    });
}

static void SDProgressCallback(void *ctx, int phase, int done, int total) {
    SDDecryptVC *vc = (__bridge SDDecryptVC *)ctx;
    dispatch_async(dispatch_get_main_queue(), ^{
        [vc showPhase:phase done:done total:total];
    });
}

@implementation SDDecryptVC

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.app.name;
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.log = [NSMutableString string];

    UIImageView *icon = [[UIImageView alloc] initWithImage:SDRoundedIcon(self.app.icon, 72)];
    UILabel *name = [UILabel new];
    name.text = self.app.name;
    name.font = [UIFont systemFontOfSize:22 weight:UIFontWeightBold];
    UILabel *meta = [UILabel new];
    meta.text = [NSString stringWithFormat:@"%@\nVersion %@", self.app.bundleID, self.app.version];
    meta.numberOfLines = 0;
    meta.font = [UIFont systemFontOfSize:14];
    meta.textColor = UIColor.secondaryLabelColor;
    UIStackView *titles = [[UIStackView alloc] initWithArrangedSubviews:@[name, meta]];
    titles.axis = UILayoutConstraintAxisVertical;
    titles.spacing = 4;
    UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[icon, titles]];
    header.spacing = 14;
    header.alignment = UIStackViewAlignmentCenter;
    [icon.widthAnchor constraintEqualToConstant:72].active = YES;
    [icon.heightAnchor constraintEqualToConstant:72].active = YES;

    self.compressSwitch = [UISwitch new];
    self.compressSwitch.on = YES;
    self.compressSwitch.onTintColor = SDAccent();
    UILabel *compressLabel = [UILabel new];
    compressLabel.text = @"Compress IPA (smaller, slower)";
    UIStackView *compressRow = [[UIStackView alloc] initWithArrangedSubviews:@[compressLabel, self.compressSwitch]];
    compressRow.alignment = UIStackViewAlignmentCenter;

    self.decryptButton = [self bigButton:@"Decrypt to IPA" filled:YES action:@selector(startDecrypt)];
    self.shareButton = [self bigButton:@"Share IPA" filled:NO action:@selector(shareIPA)];
    self.shareButton.hidden = YES;

    self.progressBar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    self.progressBar.progressTintColor = SDAccent();
    self.progressBar.hidden = YES;
    self.phaseLabel = [UILabel new];
    self.phaseLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    self.phaseLabel.textColor = UIColor.secondaryLabelColor;
    self.phaseLabel.text = [NSString stringWithFormat:@"Installed at %@", self.app.path.stringByDeletingLastPathComponent.lastPathComponent];

    self.logView = [UITextView new];
    self.logView.editable = NO;
    self.logView.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    self.logView.backgroundColor = UIColor.secondarySystemBackgroundColor;
    self.logView.layer.cornerRadius = 10;
    self.logView.textContainerInset = UIEdgeInsetsMake(10, 8, 10, 8);

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[
        header, compressRow, self.decryptButton, self.shareButton, self.progressBar, self.phaseLabel, self.logView]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 14;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stack];
    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:g.topAnchor constant:16],
        [stack.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-16],
        [stack.bottomAnchor constraintEqualToAnchor:g.bottomAnchor constant:-12],
    ]];
}

- (UIButton *)bigButton:(NSString *)title filled:(BOOL)filled action:(SEL)action {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    b.layer.cornerRadius = 12;
    b.backgroundColor = filled ? SDAccent() : UIColor.secondarySystemBackgroundColor;
    [b setTitleColor:filled ? UIColor.blackColor : SDAccent() forState:UIControlStateNormal];
    [b setTitleColor:UIColor.secondaryLabelColor forState:UIControlStateDisabled];
    [b.heightAnchor constraintEqualToConstant:50].active = YES;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)appendLog:(NSString *)line error:(BOOL)isError {
    [self.log appendString:line];
    self.logView.text = self.log;
    if (self.logView.text.length) {
        [self.logView scrollRangeToVisible:NSMakeRange(self.logView.text.length - 1, 1)];
    }
}

- (void)showPhase:(int)phase done:(int)done total:(int)total {
    NSArray *names = @[@"Copying app…", @"Decrypting binaries…", @"Packing IPA…"];
    NSString *name = phase >= 0 && phase < (int)names.count ? names[phase] : @"Working…";
    if (total > 0) {
        self.phaseLabel.text = [NSString stringWithFormat:@"%@ %d / %d", name, done, total];
        float base = phase == SD_PHASE_COPY ? 0 : phase == SD_PHASE_DECRYPT ? 0.15f : 0.55f;
        float span = phase == SD_PHASE_COPY ? 0.15f : phase == SD_PHASE_DECRYPT ? 0.40f : 0.45f;
        [self.progressBar setProgress:base + span * (float)done / (float)total animated:YES];
    } else {
        self.phaseLabel.text = name;
    }
}

- (void)startDecrypt {
    if (sdBusy) return;
    sdBusy = YES;
    self.decryptButton.enabled = NO;
    self.decryptButton.backgroundColor = UIColor.tertiarySystemFillColor;
    self.shareButton.hidden = YES;
    self.progressBar.hidden = NO;
    self.progressBar.progress = 0;
    [self.log setString:@""];
    self.logView.text = @"";
    self.navigationItem.hidesBackButton = YES;

    UIApplication *uiApp = UIApplication.sharedApplication;
    uiApp.idleTimerDisabled = YES;
    __block UIBackgroundTaskIdentifier bg = [uiApp beginBackgroundTaskWithExpirationHandler:^{
        [uiApp endBackgroundTask:bg];
        bg = UIBackgroundTaskInvalid;
    }];

    NSString *path = self.app.path;
    int level = self.compressSwitch.on ? 6 : 0;
    sd_set_callbacks(SDLogCallback, SDProgressCallback, (__bridge void *)self);

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        char ipa[4096] = {0};
        SDStats st;
        int rc = sd_decrypt_app(path.fileSystemRepresentation, SD_DEFAULT_OUT, level, 0, ipa, sizeof ipa, &st);
        NSString *ipaPath = ipa[0] ? [NSString stringWithUTF8String:ipa] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            sd_set_callbacks(NULL, NULL, NULL);
            sdBusy = NO;
            uiApp.idleTimerDisabled = NO;
            if (bg != UIBackgroundTaskInvalid) [uiApp endBackgroundTask:bg];
            self.navigationItem.hidesBackButton = NO;
            self.decryptButton.enabled = YES;
            self.decryptButton.backgroundColor = SDAccent();
            [self.decryptButton setTitle:@"Decrypt again" forState:UIControlStateNormal];
            self.progressBar.progress = rc == 1 ? 0 : 1;
            self.ipaPath = ipaPath;
            self.shareButton.hidden = ipaPath == nil;
            if (rc == 0) {
                self.phaseLabel.text = [NSString stringWithFormat:@"Done — %d binaries decrypted", st.decrypted];
            } else if (rc == 2) {
                self.phaseLabel.text = @"Finished with problems — check the log";
                [self appendLog:[NSString stringWithFormat:
                    @"\nIf a binary failed with \"Operation not permitted\", try the command line as root:\n"
                     "  sudo snoopdecrypt decrypt %@\n", self.app.bundleID] error:YES];
            } else {
                self.phaseLabel.text = @"Failed — check the log";
            }
        });
    });
}

- (void)shareIPA {
    if (self.ipaPath) SDShare(self, [NSURL fileURLWithPath:self.ipaPath], self.shareButton);
}

@end

#pragma mark - Apps list

@interface SDAppsVC : UITableViewController <UISearchResultsUpdating>
@property (nonatomic, strong) NSArray<SDApp *> *apps, *shown;
@end

@implementation SDAppsVC

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Apps";
    self.navigationController.navigationBar.prefersLargeTitles = YES;
    self.tableView.rowHeight = 64;
    UISearchController *sc = [[UISearchController alloc] initWithSearchResultsController:nil];
    sc.searchResultsUpdater = self;
    sc.obscuresBackgroundDuringPresentation = NO;
    sc.searchBar.placeholder = @"Search name or bundle ID";
    self.navigationItem.searchController = sc;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.refreshControl = [UIRefreshControl new];
    [self.refreshControl addTarget:self action:@selector(reload) forControlEvents:UIControlEventValueChanged];
    [self reload];
}

- (void)reload {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray *apps = SDScanApps();
        dispatch_async(dispatch_get_main_queue(), ^{
            self.apps = apps;
            [self updateSearchResultsForSearchController:self.navigationItem.searchController];
            [self.refreshControl endRefreshing];
            if (apps.count == 0) {
                UILabel *empty = [UILabel new];
                empty.text = @"No App Store apps found.\nSnoopDecrypt needs a jailbroken device.";
                empty.numberOfLines = 0;
                empty.textAlignment = NSTextAlignmentCenter;
                empty.textColor = UIColor.secondaryLabelColor;
                self.tableView.backgroundView = empty;
            } else {
                self.tableView.backgroundView = nil;
            }
        });
    });
}

- (void)updateSearchResultsForSearchController:(UISearchController *)sc {
    NSString *q = sc.searchBar.text;
    if (q.length == 0) self.shown = self.apps;
    else self.shown = [self.apps filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(SDApp *a, NSDictionary *b) {
        return [a.name localizedCaseInsensitiveContainsString:q] || [a.bundleID localizedCaseInsensitiveContainsString:q];
    }]];
    [self.tableView reloadData];
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return self.shown.count; }

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"app"];
    if (!c) c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"app"];
    SDApp *a = self.shown[ip.row];
    c.textLabel.text = a.name;
    c.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", a.bundleID, a.version];
    c.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    c.imageView.image = SDRoundedIcon(a.icon, 44);
    c.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return c;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    SDDecryptVC *vc = [SDDecryptVC new];
    vc.app = self.shown[ip.row];
    [self.navigationController pushViewController:vc animated:YES];
}

@end

#pragma mark - Library of decrypted IPAs

@interface SDLibraryVC : UITableViewController
@property (nonatomic, strong) NSArray<NSString *> *files;
@end

@implementation SDLibraryVC

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Decrypted";
    self.navigationController.navigationBar.prefersLargeTitles = YES;
    self.refreshControl = [UIRefreshControl new];
    [self.refreshControl addTarget:self action:@selector(reload) forControlEvents:UIControlEventValueChanged];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reload];
}

- (void)reload {
    NSString *dir = @SD_DEFAULT_OUT;
    NSArray *all = [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil] ?: @[];
    NSMutableArray *ipas = [NSMutableArray array];
    for (NSString *f in all) if ([f.pathExtension isEqualToString:@"ipa"]) [ipas addObject:[dir stringByAppendingPathComponent:f]];
    [ipas sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        NSDate *da = [NSFileManager.defaultManager attributesOfItemAtPath:a error:nil].fileModificationDate;
        NSDate *db = [NSFileManager.defaultManager attributesOfItemAtPath:b error:nil].fileModificationDate;
        return [db compare:da];
    }];
    self.files = ipas;
    [self.tableView reloadData];
    [self.refreshControl endRefreshing];
    if (ipas.count == 0) {
        UILabel *empty = [UILabel new];
        empty.text = @"Decrypted IPAs appear here.\nSaved in " SD_DEFAULT_OUT;
        empty.numberOfLines = 0;
        empty.textAlignment = NSTextAlignmentCenter;
        empty.textColor = UIColor.secondaryLabelColor;
        empty.font = [UIFont systemFontOfSize:14];
        self.tableView.backgroundView = empty;
    } else {
        self.tableView.backgroundView = nil;
    }
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return self.files.count; }

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"ipa"];
    if (!c) c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"ipa"];
    NSString *path = self.files[ip.row];
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    c.textLabel.text = path.lastPathComponent;
    c.textLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    c.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", SDFileSize(attrs.fileSize),
        [NSDateFormatter localizedStringFromDate:attrs.fileModificationDate dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterShortStyle]];
    c.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    c.imageView.image = [UIImage systemImageNamed:@"shippingbox.fill"];
    c.imageView.tintColor = SDAccent();
    return c;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    SDShare(self, [NSURL fileURLWithPath:self.files[ip.row]], [tv cellForRowAtIndexPath:ip]);
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tv trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)ip {
    NSString *path = self.files[ip.row];
    UIContextualAction *del = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:@"Delete"
        handler:^(UIContextualAction *a, UIView *v, void (^done)(BOOL)) {
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            [self reload];
            done(YES);
        }];
    return [UISwipeActionsConfiguration configurationWithActions:@[del]];
}

@end

#pragma mark - App delegate

@interface SDAppDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

@implementation SDAppDelegate

- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)opts {
    UINavigationController *apps = [[UINavigationController alloc] initWithRootViewController:[SDAppsVC new]];
    apps.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"Apps" image:[UIImage systemImageNamed:@"square.grid.2x2"] tag:0];
    UINavigationController *lib = [[UINavigationController alloc] initWithRootViewController:[SDLibraryVC new]];
    lib.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"Decrypted" image:[UIImage systemImageNamed:@"shippingbox"] tag:1];
    UITabBarController *tabs = [UITabBarController new];
    tabs.viewControllers = @[apps, lib];
    tabs.tabBar.tintColor = SDAccent();

    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.tintColor = SDAccent();
    self.window.rootViewController = tabs;
    [self.window makeKeyAndVisible];
    return YES;
}

@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([SDAppDelegate class]));
    }
}
