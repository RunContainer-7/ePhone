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

UIViewController *S5LBoxMakeRootViewController(void) {
    // These are the launch steps S5LBox's own AppDelegate performs. ePhone owns
    // the app lifecycle, so we do them here before showing the machine list.
    VMSettings *settings = [VMSettings sharedSettings];
    [settings ensureUserVisibleDirectories];
    [VMIPALibrary directoryWithError:NULL];
    (void)[VMFirmwareDownloader sharedDownloader];

    VMInstanceListViewController *list =
        [[VMInstanceListViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    list.showsSetupWhenNeeded = YES;

    UINavigationController *navigation =
        [[UINavigationController alloc] initWithRootViewController:list];
    navigation.navigationBar.prefersLargeTitles = YES;

    // S5LBox was written as an app root, so its list has no Close button. Add
    // one here: without it a full-screen cover would have no way back.
    __weak UINavigationController *weakNavigation = navigation;
    UIBarButtonItem *close = [[UIBarButtonItem alloc] initWithTitle:@"Close"
        style:UIBarButtonItemStylePlain target:nil action:nil];
    close.primaryAction = [UIAction actionWithHandler:^(__unused UIAction *action) {
        [weakNavigation dismissViewControllerAnimated:YES completion:nil];
    }];
    list.navigationItem.leftBarButtonItem = close;
    return navigation;
}
