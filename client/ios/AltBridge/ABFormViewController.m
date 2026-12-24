#import "ABFormViewController.h"
#import "ABTheme.h"

@implementation ABFormField
+ (instancetype)fieldWithKey:(NSString *)key title:(NSString *)title {
    ABFormField *field = [ABFormField new];
    field.key = key;
    field.title = title;
    field.keyboardType = UIKeyboardTypeDefault;
    return field;
}
@end

/// UI 层字典/数组类型防御
static NSString *ABFormString(id value) {
    return [value isKindOfClass:NSString.class] ? value : @"";
}
static NSDictionary *ABFormDict(id value) {
    return [value isKindOfClass:NSDictionary.class] ? value : @{};
}

@interface ABFormViewController ()
@property (nonatomic, strong) NSMutableDictionary<NSString *, UITextField *> *textFields;
@property (nonatomic, strong) UIBarButtonItem *saveButton;
@property (nonatomic, strong, nullable) UIBarButtonItem *helpItem;
@end

@implementation ABFormViewController

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [ABTheme applyReadableWidthToTableView:self.tableView];
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.formTitle;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.textFields = [NSMutableDictionary dictionary];
    if (self.navigationController.viewControllers.firstObject == self) {
        self.navigationItem.leftBarButtonItem =
            [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
                                                          target:self action:@selector(cancelTapped)];
    }
    self.saveButton = [[UIBarButtonItem alloc]
        initWithTitle:self.saveTitle ?: @"保存" style:UIBarButtonItemStyleDone
               target:self action:@selector(saveTapped)];
    self.navigationItem.rightBarButtonItem = self.saveButton;
    // 有字段说明才放右上角一个入口（保存按钮左侧）；没有就不放
    BOOL hasHelp = self.formFooter.length > 0;
    for (ABFormField *field in self.fields) {
        if ([field isKindOfClass:ABFormField.class] && field.footer.length > 0)
            hasHelp = YES;
    }
    if (hasHelp) {
        __weak typeof(self) weakSelf = self;
        [self ab_installHelpButtonWithTitle:self.formTitle.length > 0
                ? [self.formTitle stringByAppendingString:@"说明"] : @"说明"
                           sectionsProvider:^NSArray<NSDictionary *> *{
            return [weakSelf helpSections];
        }];
        self.helpItem = self.navigationItem.rightBarButtonItems.lastObject;
    }
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    // 表单页与发布/我的同一家族：insetGrouped 分组卡（内容列表页才是 plain）
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.tableView.backgroundColor = UIColor.systemGroupedBackgroundColor;
    [self updateSavingUI]; // saving 可能在 viewDidLoad 前就被置上
}

- (void)setSaving:(BOOL)saving {
    if (_saving == saving) return;
    _saving = saving;
    if (self.isViewLoaded) [self updateSavingUI];
}

- (void)updateSavingUI {
    if (!self.saveButton) return;
    if (self.saving) {
        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc]
            initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        [spinner startAnimating];
        UIBarButtonItem *spinnerItem =
            [[UIBarButtonItem alloc] initWithCustomView:spinner];
        self.navigationItem.rightBarButtonItems = self.helpItem
            ? @[spinnerItem, self.helpItem] : @[spinnerItem];
        [self.view endEditing:YES];
    } else {
        self.navigationItem.rightBarButtonItems = self.helpItem
            ? @[self.saveButton, self.helpItem] : @[self.saveButton];
    }
    self.saveButton.enabled = !self.saving;
    self.navigationItem.leftBarButtonItem.enabled = !self.saving;
    self.navigationItem.hidesBackButton = self.saving;
    // 验证中不许滑动关 sheet（sheet 是外层 nav，两个都要置）
    self.modalInPresentation = self.saving;
    self.navigationController.modalInPresentation = self.saving;
    self.tableView.userInteractionEnabled = !self.saving;
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    // AX 字号切换时字段行改纵向排布，需要重建行
    if (self.isViewLoaded &&
        ![previousTraitCollection.preferredContentSizeCategory
            isEqualToString:self.traitCollection.preferredContentSizeCategory]) {
        // 先把已输入内容存回字段，重建行不丢字
        for (ABFormField *field in self.fields) {
            if ([field isKindOfClass:ABFormField.class] &&
                self.textFields[field.key]) {
                field.value = self.textFields[field.key].text;
            }
        }
        [self.tableView reloadData];
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    // 第一个空字段自动聚焦，少点一次
    for (ABFormField *field in self.fields) {
        if (![field isKindOfClass:ABFormField.class]) continue;
        UITextField *textField = self.textFields[field.key];
        if (textField.text.length == 0) {
            [textField becomeFirstResponder];
            break;
        }
    }
}

- (void)cancelTapped {
    if (self.saving) return;
    if (self.navigationController.viewControllers.count > 1 &&
        self.navigationController.viewControllers.firstObject != self) {
        [self.navigationController popViewControllerAnimated:YES];
    } else {
        [self dismissViewControllerAnimated:YES completion:nil];
    }
}

- (void)saveTapped {
    if (self.saving) return; // 验证中（含回车触发）不重复提交
    NSMutableDictionary *values = [NSMutableDictionary dictionary];
    for (ABFormField *field in self.fields) {
        if (![field isKindOfClass:ABFormField.class] ||
            ![field.key isKindOfClass:NSString.class]) continue;
        values[field.key] = self.textFields[field.key].text ?: @"";
    }
    if (self.onSave && self.onSave(values)) {
        [self dismissViewControllerAnimated:YES completion:nil];
    }
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return self.presets.count > 0 ? 2 : 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (self.presets.count > 0 && section == 0) return 1;
    return self.fields.count;
}

// 字段说明（field.footer / formFooter）不占页面，汇总进右上角说明入口，
// 页面只留字段名 + 输入框。
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return nil;
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return 6;
}

- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    return 6;
}

/// 本页全部说明汇总：整表说明在前，各字段说明随后
- (NSArray<NSDictionary *> *)helpSections {
    NSMutableArray *sections = [NSMutableArray array];
    if (self.formFooter.length > 0)
        [sections addObject:@{@"title": self.formTitle ?: @"",
                               @"message": self.formFooter}];
    for (ABFormField *field in self.fields) {
        if (![field isKindOfClass:ABFormField.class] ||
            field.footer.length == 0) continue;
        [sections addObject:@{@"title": field.title ?: @"",
                               @"message": field.footer}];
    }
    return sections;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (self.presets.count > 0 && indexPath.section == 0) {
        UITableViewCell *cell = [UITableViewCell new];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        BOOL ax = self.traitCollection.preferredContentSizeCategory != nil &&
            UIContentSizeCategoryIsAccessibilityCategory(
                self.traitCollection.preferredContentSizeCategory);
        UIStackView *stack = [UIStackView new];
        // AX 字号下预设按钮纵向排布，标题换行不截断
        stack.axis = ax ? UILayoutConstraintAxisVertical
                        : UILayoutConstraintAxisHorizontal;
        stack.spacing = 10;
        stack.distribution = UIStackViewDistributionFillEqually;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        for (id presetValue in self.presets) {
            NSDictionary *preset = ABFormDict(presetValue);
            UIButtonConfiguration *config = [ABTheme glassButtonConfiguration];
            config.title = ABFormString(preset[@"title"]);
            config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
            UIButton *button = [UIButton buttonWithConfiguration:config primaryAction:nil];
            button.titleLabel.adjustsFontForContentSizeCategory = YES;
            button.titleLabel.numberOfLines = 0;
            button.titleLabel.lineBreakMode = NSLineBreakByWordWrapping;
            [button.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
            button.tag = [self.presets indexOfObject:presetValue];
            [button addTarget:self action:@selector(presetTapped:)
             forControlEvents:UIControlEventTouchUpInside];
            [stack addArrangedSubview:button];
        }
        cell.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
        cell.contentView.backgroundColor = UIColor.clearColor; // 单层卡片底
        cell.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);
        [cell.contentView addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [stack.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:10],
            [stack.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-10],
            [stack.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [stack.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        ]];
        return cell;
    }

    if (indexPath.row < 0 || indexPath.row >= (NSInteger)self.fields.count ||
        ![self.fields[indexPath.row] isKindOfClass:ABFormField.class]) {
        return [UITableViewCell new];
    }
    ABFormField *field = self.fields[indexPath.row];
    UITableViewCell *cell = [UITableViewCell new];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    cell.contentView.backgroundColor = UIColor.clearColor; // 单层卡片底
    cell.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);
    BOOL ax = self.traitCollection.preferredContentSizeCategory != nil &&
        UIContentSizeCategoryIsAccessibilityCategory(
            self.traitCollection.preferredContentSizeCategory);

    UILabel *titleLabel = [UILabel new];
    titleLabel.text = field.title;
    titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    titleLabel.adjustsFontForContentSizeCategory = YES;
    titleLabel.numberOfLines = 0; // 长标题换行，不挤压输入框到截断
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [titleLabel setContentHuggingPriority:UILayoutPriorityDefaultHigh
                                  forAxis:UILayoutConstraintAxisHorizontal];
    [titleLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                forAxis:UILayoutConstraintAxisHorizontal];

    UITextField *textField = [UITextField new];
    textField.placeholder = field.placeholder;
    textField.text = field.value;
    textField.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    textField.adjustsFontForContentSizeCategory = YES;
    textField.textAlignment = ax ? NSTextAlignmentLeft : NSTextAlignmentRight;
    textField.secureTextEntry = field.secure;
    textField.keyboardType = field.keyboardType;
    textField.accessibilityLabel = field.title;
    textField.autocorrectionType = UITextAutocorrectionTypeNo;
    textField.autocapitalizationType = field.autocapitalization
        ? UITextAutocapitalizationTypeSentences : UITextAutocapitalizationTypeNone;
    // 地址/Token/仓库名不让系统改写：关拼写、智能引号/破折号/插入删除
    if (!field.autocapitalization) {
        textField.spellCheckingType = UITextSpellCheckingTypeNo;
        textField.smartQuotesType = UITextSmartQuotesTypeNo;
        textField.smartDashesType = UITextSmartDashesTypeNo;
        textField.smartInsertDeleteType = UITextSmartInsertDeleteTypeNo;
    }
    if (field.secure) textField.textContentType = UITextContentTypePassword;
    else if (field.keyboardType == UIKeyboardTypeURL)
        textField.textContentType = UITextContentTypeURL;
    textField.returnKeyType = indexPath.row == (NSInteger)self.fields.count - 1
        ? UIReturnKeyDone : UIReturnKeyNext;
    textField.clearButtonMode = UITextFieldViewModeWhileEditing;
    textField.delegate = (id<UITextFieldDelegate>)self;
    textField.tag = indexPath.row;
    textField.translatesAutoresizingMaskIntoConstraints = NO;
    self.textFields[field.key] = textField;

    // AX 字号：标题在上、输入框在下整行宽；常规字号保持左右紧凑排布。
    // 输入框热区高度 ≥44。
    UIStackView *stack = [[UIStackView alloc]
        initWithArrangedSubviews:@[titleLabel, textField]];
    stack.axis = ax ? UILayoutConstraintAxisVertical
                    : UILayoutConstraintAxisHorizontal;
    stack.alignment = ax ? UIStackViewAlignmentFill
                         : UIStackViewAlignmentCenter;
    stack.spacing = ax ? 6 : 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [textField.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    [cell.contentView addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [stack.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:8],
        [stack.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8],
    ]];
    return cell;
}

- (void)presetTapped:(UIButton *)sender {
    if (sender.tag < 0 || sender.tag >= (NSInteger)self.presets.count) return;
    NSDictionary *preset = ABFormDict(self.presets[sender.tag]);
    NSDictionary *values = ABFormDict(preset[@"values"]);
    [values enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
        if ([key isKindOfClass:NSString.class] &&
            [value isKindOfClass:NSString.class]) {
            self.textFields[key].text = value;
        }
    }];
    [ABTheme selectionHaptic];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    NSInteger next = textField.tag + 1;
    if (next >= 0 && next < (NSInteger)self.fields.count &&
        [self.fields[next] isKindOfClass:ABFormField.class]) {
        [self.textFields[self.fields[next].key] becomeFirstResponder];
    } else {
        [self saveTapped];
    }
    return NO;
}

@end
