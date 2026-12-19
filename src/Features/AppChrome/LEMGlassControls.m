#import <UIKit/UIKit.h>
#import "MSGPPrefs.h"
#import "LEMRainbowGlass.h"
static NSArray<NSString *> *glassKeys(void){
    return @[@"lem.glass.bubbleFill",@"lem.glass.inputFill",@"lem.glass.edge",@"lem.glass.titleClarity",@"lem.glass.callsClarity",@"lem.glass.headerEdge",@"lem.rainbow.speed",@"lem.rainbow.intensity",@"lem.rainbow.transparency"];
}
@interface LEMGlassControls : UIViewController
@property(nonatomic,strong) NSMutableArray<UILabel *> *values;
@property(nonatomic,strong) NSMutableArray<UISlider *> *sliders;
@property(nonatomic,strong) UIView *preview;
@property(nonatomic,strong) CAGradientLayer *previewGradient;
@property(nonatomic,strong) NSMutableArray<UIButton *> *presetButtons;
@property(nonatomic,strong) UITextField *customField;
@property(nonatomic,strong) UISwitch *borderSwitch;
@end
@implementation LEMGlassControls
- (void)viewDidLoad{
    [super viewDidLoad];self.title=@"Tùy chỉnh kính";self.view.backgroundColor=UIColor.systemBackgroundColor;
    self.values=[NSMutableArray new];self.sliders=[NSMutableArray new];
    UIScrollView *scroll=[UIScrollView new];scroll.translatesAutoresizingMaskIntoConstraints=NO;[self.view addSubview:scroll];
    UIStackView *stack=[UIStackView new];stack.axis=UILayoutConstraintAxisVertical;stack.spacing=12;stack.translatesAutoresizingMaskIntoConstraints=NO;[scroll addSubview:stack];
    UILayoutGuide *safe=self.view.safeAreaLayoutGuide,*content=scroll.contentLayoutGuide,*frame=scroll.frameLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[[scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],[scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],[scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],[scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],[stack.topAnchor constraintEqualToAnchor:content.topAnchor constant:20],[stack.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-24],[stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:20],[stack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-20],[stack.widthAnchor constraintEqualToAnchor:frame.widthAnchor constant:-40]]];


    // ---- Custom glass border colours: presets + hex/gradient + preview ----
    UILabel *colorHeading=[UILabel new];colorHeading.text=@"MÀU VIỀN KÍNH (TẤT CẢ LIQUID GLASS)";colorHeading.font=[UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];colorHeading.textColor=UIColor.secondaryLabelColor;[stack addArrangedSubview:colorHeading];
    UILabel *borderLabel=[UILabel new];borderLabel.text=@"Bật viền kính";borderLabel.numberOfLines=0;
    self.borderSwitch=[UISwitch new];self.borderSwitch.on=[MSGPPrefs.shared rawBoolForKey:@"lem.rainbow.enabled"];self.borderSwitch.accessibilityLabel=@"Bật viền kính";
    [self.borderSwitch addTarget:self action:@selector(borderSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    UIStackView *borderRow=[[UIStackView alloc]initWithArrangedSubviews:@[borderLabel,self.borderSwitch]];borderRow.alignment=UIStackViewAlignmentCenter;borderRow.spacing=8;[stack addArrangedSubview:borderRow];
    UILabel *borderHint=[UILabel new];borderHint.text=@"Tắt để ẩn viền màu ở bong bóng, ô nhập, header, tab bar, tìm kiếm và thông báo. Chọn mẫu màu sẽ tự bật lại viền. Thanh tìm kiếm AI và tab bar dưới dùng chung màu, độ dày và nhịp chuyển màu này.";borderHint.numberOfLines=0;borderHint.font=[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];borderHint.textColor=UIColor.secondaryLabelColor;[stack addArrangedSubview:borderHint];
    self.preview=[UIView new];self.preview.layer.cornerRadius=27;self.preview.clipsToBounds=YES;
    [self.preview.heightAnchor constraintEqualToConstant:54].active=YES;
    self.previewGradient=[CAGradientLayer layer];self.previewGradient.startPoint=CGPointMake(0,.5);self.previewGradient.endPoint=CGPointMake(1,.5);
    [self.preview.layer addSublayer:self.previewGradient];
    UIView *inner=[UIView new];inner.backgroundColor=[UIColor colorWithWhite:.08 alpha:.92];inner.layer.cornerRadius=25;inner.translatesAutoresizingMaskIntoConstraints=NO;
    [self.preview addSubview:inner];
    [NSLayoutConstraint activateConstraints:@[[inner.topAnchor constraintEqualToAnchor:self.preview.topAnchor constant:2],[inner.bottomAnchor constraintEqualToAnchor:self.preview.bottomAnchor constant:-2],[inner.leadingAnchor constraintEqualToAnchor:self.preview.leadingAnchor constant:2],[inner.trailingAnchor constraintEqualToAnchor:self.preview.trailingAnchor constant:-2]]];
    UILabel *previewLabel=[UILabel new];previewLabel.text=@"Aa   Hỏi Meta AI hoặc tìm kiếm";previewLabel.textColor=UIColor.whiteColor;previewLabel.font=[UIFont systemFontOfSize:15 weight:UIFontWeightMedium];previewLabel.translatesAutoresizingMaskIntoConstraints=NO;
    [inner addSubview:previewLabel];
    [NSLayoutConstraint activateConstraints:@[[previewLabel.centerYAnchor constraintEqualToAnchor:inner.centerYAnchor],[previewLabel.leadingAnchor constraintEqualToAnchor:inner.leadingAnchor constant:18]]];
    [stack addArrangedSubview:self.preview];
    NSArray<NSArray<NSString *> *> *presets=@[@[@"rainbow",@"🌈 Cầu vồng"],@[@"sunset",@"🌇 Hoàng hôn"],@[@"ocean",@"🌊 Đại dương"],@[@"mint",@"🌿 Bạc hà"],@[@"purplepink",@"💜 Tím hồng"],@[@"gold",@"✨ Vàng"],@[@"ice",@"❄️ Băng"],@[@"mono",@"🤍 Trắng xám"],@[@"custom",@"🎨 Tùy chỉnh"]];
    self.presetButtons=[NSMutableArray new];
    for(NSUInteger row=0;row<(presets.count+2)/3;row++){
        UIStackView *btnRow=[UIStackView new];btnRow.axis=UILayoutConstraintAxisHorizontal;btnRow.spacing=8;btnRow.distribution=UIStackViewDistributionFillEqually;
        for(NSUInteger col=0;col<3;col++){
            NSUInteger idx=row*3+col;
            UIButton *b=[UIButton buttonWithType:UIButtonTypeSystem];
            if(idx>=presets.count){b.alpha=0;b.userInteractionEnabled=NO;[btnRow addArrangedSubview:b];continue;}
            [b setTitle:presets[idx][1] forState:UIControlStateNormal];
            b.titleLabel.font=[UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
            b.layer.cornerRadius=12;b.tag=(NSInteger)idx;
            b.accessibilityIdentifier=presets[idx][0];
            [b.heightAnchor constraintEqualToConstant:40].active=YES;
            [b addTarget:self action:@selector(presetTapped:) forControlEvents:UIControlEventTouchUpInside];
            [self.presetButtons addObject:b];[btnRow addArrangedSubview:b];
        }
        [stack addArrangedSubview:btnRow];
    }
    UILabel *customHint=[UILabel new];customHint.text=@"Màu tùy chỉnh: nhập mã hex, cách nhau bằng dấu phẩy. 1 màu = viền một màu, nhiều màu = gradient chuyển màu (tối đa 8). Ví dụ: #FF2E9E, #7C4DFF, #00C9FF. Tốc độ chuyển màu chỉnh ở thanh trượt “Tốc độ chuyển màu” bên dưới (kéo hết trái = đứng yên). Áp dụng cho bong bóng chat, ô nhập, header, tab bar, tìm kiếm và thông báo nổi.";customHint.numberOfLines=0;customHint.font=[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];customHint.textColor=UIColor.secondaryLabelColor;[stack addArrangedSubview:customHint];
    self.customField=[UITextField new];
    self.customField.placeholder=@"#FF2E9E, #7C4DFF, #00C9FF";
    self.customField.text=[MSGPPrefs.shared stringForKey:@"lem.rainbow.custom"];
    self.customField.borderStyle=UITextBorderStyleRoundedRect;
    self.customField.autocapitalizationType=UITextAutocapitalizationTypeNone;
    self.customField.autocorrectionType=UITextAutocorrectionTypeNo;
    self.customField.font=[UIFont monospacedSystemFontOfSize:14 weight:UIFontWeightRegular];
    [self.customField.heightAnchor constraintEqualToConstant:44].active=YES;
    [stack addArrangedSubview:self.customField];
    UIButton *apply=[UIButton buttonWithType:UIButtonTypeSystem];[apply setTitle:@"Áp dụng màu tùy chỉnh" forState:UIControlStateNormal];apply.titleLabel.font=[UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    [apply addTarget:self action:@selector(applyCustom:) forControlEvents:UIControlEventTouchUpInside];[stack addArrangedSubview:apply];
    // Neon/Full used to be outer LEM Mod toggles; they live here now so the
    // outer list stays clean while the effect remains adjustable.
    for(NSArray<NSString *> *opt in @[@[@"lem.rainbow.neon",@"Neon — viền sáng và dày hơn"],@[@"lem.rainbow.full",@"Full — tô nhẹ nền kính theo màu viền"]]){
        UILabel *l=[UILabel new];l.text=opt[1];l.numberOfLines=0;
        UISwitch *sw=[UISwitch new];sw.on=[MSGPPrefs.shared rawBoolForKey:opt[0]];sw.accessibilityIdentifier=opt[0];sw.accessibilityLabel=opt[1];
        [sw addTarget:self action:@selector(glassSwitchChanged:) forControlEvents:UIControlEventValueChanged];
        UIStackView *r=[[UIStackView alloc]initWithArrangedSubviews:@[l,sw]];r.alignment=UIStackViewAlignmentCenter;r.spacing=8;[stack addArrangedSubview:r];
    }
    [self refreshColorUI];
    NSArray *names=@[@"Màu nền còn lại của bong bóng",@"Màu nền còn lại của ô nhập",@"Độ sáng viền kính",@"Độ trong kính avatar + tên",@"Độ trong kính gọi thoại + video",@"Độ sáng viền header",@"Tốc độ chuyển màu",@"Cường độ cầu vồng",@"Độ trong màu nền cầu vồng"];
    NSArray *keys=glassKeys();
    for(NSUInteger i=0;i<keys.count;i++){
        if(i==0||i==3||i==6){
            UILabel *heading=[UILabel new];heading.text=i==0?@"KÍNH TIN NHẮN":(i==3?@"KÍNH HEADER CỐ ĐỊNH":@"RAINBOW GLASS");heading.font=[UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];heading.textColor=UIColor.secondaryLabelColor;[stack addArrangedSubview:heading];
        }
        UILabel *label=[UILabel new];label.text=names[i];label.numberOfLines=0;
        UILabel *value=[UILabel new];value.font=[UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightMedium];value.textColor=UIColor.secondaryLabelColor;
        [value setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *row=[[UIStackView alloc]initWithArrangedSubviews:@[label,value]];row.alignment=UIStackViewAlignmentCenter;row.spacing=8;[stack addArrangedSubview:row];
        UISlider *slider=[UISlider new];slider.minimumValue=0;slider.maximumValue=1;slider.value=[MSGPPrefs.shared doubleForKey:keys[i]];slider.tag=(NSInteger)i;
        slider.accessibilityLabel=names[i];value.text=[NSString stringWithFormat:@"%.0f%%",slider.value*100];
        [self.values addObject:value];[self.sliders addObject:slider];
        [slider addTarget:self action:@selector(sliderPreview:) forControlEvents:UIControlEventValueChanged];
        [slider addTarget:self action:@selector(sliderChanged:) forControlEvents:UIControlEventTouchUpInside|UIControlEventTouchUpOutside|UIControlEventTouchCancel];[stack addArrangedSubview:slider];
    }
    UILabel *hint=[UILabel new];hint.text=@"Với bong bóng và ô nhập: kéo trái để bớt màu nền. Với header: kéo phải để tăng độ trong; mức 50% trở lên dùng native Clear Glass khi được hỗ trợ. Pure Glass có thể nâng độ trong header lên tối thiểu 92%. Mức 100% vẫn giữ hiệu ứng khúc xạ và viền native. Lưu khi thả thanh trượt.";hint.numberOfLines=0;hint.font=[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];hint.textColor=UIColor.secondaryLabelColor;[stack addArrangedSubview:hint];
    UIButton *reset=[UIButton buttonWithType:UIButtonTypeSystem];[reset setTitle:@"Khôi phục mặc định kính header" forState:UIControlStateNormal];[reset addTarget:self action:@selector(resetHeader:) forControlEvents:UIControlEventTouchUpInside];[stack addArrangedSubview:reset];
    UIButton *all=[UIButton buttonWithType:UIButtonTypeSystem];[all setTitle:@"Khôi phục kính tin nhắn Beta 7" forState:UIControlStateNormal];[all addTarget:self action:@selector(reset:) forControlEvents:UIControlEventTouchUpInside];[stack addArrangedSubview:all];
}

- (void)viewDidLayoutSubviews{
    [super viewDidLayoutSubviews];
    self.previewGradient.frame=self.preview.bounds;
    LEMRainbowApply(self.preview,27);
}
- (void)refreshColorUI{
    // Saved choice, not Pause-all-masked runtime state.
    BOOL borderOn=[MSGPPrefs.shared rawBoolForKey:@"lem.rainbow.enabled"];
    self.borderSwitch.on=borderOn;self.preview.alpha=borderOn?1:.35;
    NSMutableArray *colors=[NSMutableArray new];
    for(UIColor *c in LEMRainbowPaletteColors())[colors addObject:(__bridge id)c.CGColor];
    if(colors.count==1)[colors addObject:colors[0]];
    self.previewGradient.colors=colors;
    self.previewGradient.frame=self.preview.bounds;
    LEMRainbowSyncAll();
    NSString *current=[MSGPPrefs.shared stringForKey:@"lem.rainbow.preset"]?:@"rainbow";
    for(UIButton *b in self.presetButtons){
        BOOL selected=[b.accessibilityIdentifier isEqualToString:current];
        b.backgroundColor=selected?[UIColor.systemBlueColor colorWithAlphaComponent:.22]:UIColor.secondarySystemFillColor;
        [b setTitleColor:selected?UIColor.systemBlueColor:UIColor.labelColor forState:UIControlStateNormal];
        b.layer.borderWidth=selected?1.5:0;b.layer.borderColor=UIColor.systemBlueColor.CGColor;
    }
}
- (void)borderSwitchChanged:(UISwitch *)sender{
    [MSGPPrefs.shared setBool:sender.on forKey:@"lem.rainbow.enabled"];
    if(sender.on){[MSGPPrefs.shared setBool:YES forKey:@"lem.rainbow.banner"];[MSGPPrefs.shared setBool:YES forKey:@"lem.rainbow.search"];}
    [MSGPPrefs.shared commit];[self refreshColorUI];
}
- (void)presetTapped:(UIButton *)sender{
    [MSGPPrefs.shared setString:sender.accessibilityIdentifier forKey:@"lem.rainbow.preset"];
    [MSGPPrefs.shared setBool:YES forKey:@"lem.rainbow.enabled"];
    [MSGPPrefs.shared setBool:YES forKey:@"lem.rainbow.banner"];
    [MSGPPrefs.shared setBool:YES forKey:@"lem.rainbow.search"];
    [MSGPPrefs.shared commit];[self refreshColorUI];
}
- (void)applyCustom:(UIButton *)sender{
    [MSGPPrefs.shared setString:self.customField.text?:@"" forKey:@"lem.rainbow.custom"];
    [MSGPPrefs.shared setString:@"custom" forKey:@"lem.rainbow.preset"];
    [MSGPPrefs.shared setBool:YES forKey:@"lem.rainbow.enabled"];
    [MSGPPrefs.shared setBool:YES forKey:@"lem.rainbow.banner"];
    [MSGPPrefs.shared setBool:YES forKey:@"lem.rainbow.search"];
    [MSGPPrefs.shared commit];[self refreshColorUI];
    [self.view endEditing:YES];
}
-(void)glassSwitchChanged:(UISwitch *)sender{
    [MSGPPrefs.shared setBool:sender.on forKey:sender.accessibilityIdentifier];
    [MSGPPrefs.shared commit];
}
- (void)sliderPreview:(UISlider *)sender{
    if(sender.tag<0||sender.tag>=(NSInteger)self.values.count)return;
    self.values[(NSUInteger)sender.tag].text=[NSString stringWithFormat:@"%.0f%%",sender.value*100];
}
- (void)sliderChanged:(UISlider *)sender{
    NSArray *keys=glassKeys();if(sender.tag<0||sender.tag>=(NSInteger)keys.count)return;
    [self sliderPreview:sender];[MSGPPrefs.shared setDouble:sender.value forKey:keys[(NSUInteger)sender.tag]];[MSGPPrefs.shared commit];
}
- (void)resetHeader:(UIButton *)sender{
    NSArray *keys=glassKeys();NSArray *defaults=@[@.88,@.88,@.18];
    for(NSUInteger i=3;i<6;i++){double v=[defaults[i-3] doubleValue];[MSGPPrefs.shared setDouble:v forKey:keys[i]];self.sliders[i].value=v;[self sliderPreview:self.sliders[i]];}
    [MSGPPrefs.shared commit];
}
- (void)reset:(UIButton *)sender{
    NSArray *keys=glassKeys();NSArray *defaults=@[@.56,@.12,@0];
    for(NSUInteger i=0;i<3;i++){double v=[defaults[i] doubleValue];[MSGPPrefs.shared setDouble:v forKey:keys[i]];self.sliders[i].value=v;[self sliderPreview:self.sliders[i]];}
    [MSGPPrefs.shared setBool:NO forKey:@"lem.glass.pure"];[MSGPPrefs.shared commit];
}
@end
UIViewController *LEMGlassSettings(void){return [LEMGlassControls new];}
