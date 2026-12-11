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
    return navigation;
}
