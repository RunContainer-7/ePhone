//
//  S5LBoxHost.m
//  ePhone
//
//  S5LBox is MIT licensed. Its engine and UI are compiled into ePhone.
//

#import "S5LBoxHost.h"
#import "VMInstanceListViewController.h"
#import "VMSettings.h"
#import "VMIPALibrary.h"
#import "VMFirmwareDownloader.h"

// The S5LBox list sets its own Edit button in viewDidLoad. Add Close after it
// has done so, otherwise the button is replaced before the screen appears.
@interface S5LBoxInstanceListViewController : VMInstanceListViewController
@end

@implementation S5LBoxInstanceListViewController

- (void)viewDidLoad {
    [super viewDidLoad];

    __weak S5LBoxInstanceListViewController *weakSelf = self;
    UIBarButtonItem *close = [[UIBarButtonItem alloc] initWithTitle:@"Close"
        style:UIBarButtonItemStylePlain target:nil action:nil];
    close.primaryAction = [UIAction actionWithHandler:^(__unused UIAction *action) {
        [weakSelf.navigationController dismissViewControllerAnimated:YES completion:nil];
    }];

    NSMutableArray<UIBarButtonItem *> *items = [NSMutableArray arrayWithObject:close];
    [items addObjectsFromArray:self.navigationItem.leftBarButtonItems ?: @[]];
    self.navigationItem.leftBarButtonItems = items;
}

@end

UIViewController *S5LBoxMakeRootViewController(void) {
    // These are the launch steps S5LBox's own AppDelegate performs. ePhone owns
    // the app lifecycle, so we do them here before showing the machine list.
    VMSettings *settings = [VMSettings sharedSettings];
    [settings ensureUserVisibleDirectories];
    [VMIPALibrary directoryWithError:NULL];
    (void)[VMFirmwareDownloader sharedDownloader];

    S5LBoxInstanceListViewController *list =
        [[S5LBoxInstanceListViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    list.showsSetupWhenNeeded = YES;

    UINavigationController *navigation =
        [[UINavigationController alloc] initWithRootViewController:list];
    navigation.navigationBar.prefersLargeTitles = YES;
    return navigation;
}
