#import "lycRootListController.h"

@implementation lycRootListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
}

- (void)github {
    NSURL *url = [NSURL URLWithString:@"https://github.com/j1ans"];
    [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
}


@end

@interface lycSourceOrderController : PSViewController <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic) BOOL qqFirst;
@end

@implementation lycSourceOrderController

- (void)loadView {
    self.title = @"翻译来源顺序";
    self.qqFirst = [[self readPreferenceValue:self.specifier] isEqual:@"qq"];

    UITableView *table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    table.dataSource = self;
    table.delegate = self;
    table.allowsSelectionDuringEditing = NO;
    [table registerClass:UITableViewCell.class forCellReuseIdentifier:@"SourceOrder"];
    [table setEditing:YES animated:NO];
    self.view = table;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return 2;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"SourceOrder" forIndexPath:indexPath];
    BOOL qq = (indexPath.row == 0) == self.qqFirst;
    cell.textLabel.text = qq ? @"QQ 音乐" : @"网易云音乐";
    cell.showsReorderControl = YES;
    return cell;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return @"拖动右侧手柄调整翻译来源的优先顺序。";
}

- (UITableViewCellEditingStyle)tableView:(UITableView *)tableView editingStyleForRowAtIndexPath:(NSIndexPath *)indexPath {
    return UITableViewCellEditingStyleNone;
}

- (BOOL)tableView:(UITableView *)tableView shouldIndentWhileEditingRowAtIndexPath:(NSIndexPath *)indexPath {
    return NO;
}

- (void)tableView:(UITableView *)tableView moveRowAtIndexPath:(NSIndexPath *)source
      toIndexPath:(NSIndexPath *)destination {
    if (source.row == destination.row) return;
    self.qqFirst = !self.qqFirst;
    NSString *sourcePreference = self.qqFirst ? @"qq" : @"netease";
    [self setPreferenceValue:sourcePreference specifier:self.specifier];
}

@end
