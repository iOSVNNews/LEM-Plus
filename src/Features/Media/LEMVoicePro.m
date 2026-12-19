#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <math.h>
#import <CommonCrypto/CommonDigest.h>
#import <opus.h>
#import "MSGPPrefs.h"
static BOOL exactMethod(Method m,unsigned argc,char ret,const char *args){
 if(!m||method_getNumberOfArguments(m)!=argc+2)return NO;
 char type[32]={0};method_getReturnType(m,type,sizeof(type));if(type[0]!=ret)return NO;
 for(unsigned i=0;i<argc;i++){method_getArgumentType(m,i+2,type,sizeof(type));if(type[0]!=args[i])return NO;}return YES;
}
static BOOL LEMSignature(id o,SEL s,unsigned argc,char ret,const char *args){return o&&exactMethod(class_getInstanceMethod(object_getClass(o),s),argc,ret,args);}
static id LEMGet(id o,NSString *key){SEL s=NSSelectorFromString(key);return LEMSignature(o,s,0,'@',"")?((id(*)(id,SEL))objc_msgSend)(o,s):nil;}
static BOOL installIMP(Class c,SEL sel,IMP imp,Method m){
 if(!c||!m||!imp)return NO;
 if(!class_addMethod(c,sel,imp,method_getTypeEncoding(m)))class_replaceMethod(c,sel,imp,method_getTypeEncoding(m));
 return method_getImplementation(class_getInstanceMethod(c,sel))==imp;
}
static NSString *const NV=@"lem.voice9.enabled";
static BOOL nvReady;
static NSMutableArray<NSString *> *nvInstalled;
static NSMutableDictionary<NSString *,NSNumber *> *nvCounts;
static NSString *nvAssetState=@"Chưa có asset";


static char nvEngineKey;
static NSString *const NVStyle=@"lem.voice9.style";
extern int lem_world_voice(const float *,float *,int,int,double,double);
static NSArray<NSString *> *nvStyleNames(void){return @[@"Nữ cao độ • DSP",@"Nữ nhẹ nhàng • WORLD",@"Nữ ngọt ngào • WORLD",@"Nữ trưởng thành • WORLD",@"Anime • DSP",@"Nam trầm • DSP"];}
static NSInteger nvStyle(void){NSInteger n=(NSInteger)[MSGPPrefs.shared doubleForKey:NVStyle];return n>=0&&n<6?n:0;}
static NSString *nvEffectState=@"Chưa thử";
static NSString *nvRenderState=@"Chưa xuất",*nvSendState=@"Chưa gửi";
static NSString *nvContainerState=@"Chưa nhận dạng";
static NSString *nvGateState=@"Chưa kiểm tra",*nvResetState=@"Chưa reset";
static IMP nvNativeSend;
static NSUInteger nvRenderAttempts,nvRenderErrors;
static BOOL nvPlayReady,nvSendReady;
static NSUInteger nvRendered,nvListened,nvHandedOff,nvBlocked;
static void nvAlert(UIViewController *vc,NSString *title,NSString *msg){
 if(!vc.viewIfLoaded.window||vc.presentedViewController)return;
 UIAlertController *a=[UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
 [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
 [vc presentViewController:a animated:YES completion:nil];
}
@interface LEMVoice29State : NSObject <AVAudioPlayerDelegate>
@property(nonatomic,strong) NSURL *source,*output;
@property(nonatomic,strong) NSDictionary *fingerprint,*outputFingerprint;
@property(nonatomic,strong) AVAudioPlayer *player;
@property(nonatomic,assign) BOOL rendering,heard,submitted,cancelled;
@property(nonatomic,weak) UIAlertController *progress;
@property(nonatomic,weak) UIAlertAction *sendAction;
@property(nonatomic,assign) NSInteger style;
@end
@implementation LEMVoice29State
- (void)audioPlayerDidFinishPlaying:(AVAudioPlayer *)p successfully:(BOOL)ok{
 if(p!=self.player||self.cancelled||self.submitted)return;
 __weak LEMVoice29State *weakSelf=self;
 dispatch_async(dispatch_get_main_queue(),^{LEMVoice29State *st=weakSelf;if(!st||p!=st.player||st.cancelled||st.submitted)return;
 st.heard=ok;st.sendAction.enabled=ok;
 if(ok){nvListened++;nvEffectState=@"Đã nghe hết file giọng đã chỉnh";}
 else nvEffectState=@"Nghe thử bị gián đoạn";});
}
- (void)dealloc{
 [self.player stop];
 if(self.output&&!self.submitted)[NSFileManager.defaultManager removeItemAtURL:self.output error:nil];
}
@end
static Ivar nvURLIvar(id obj){
 Class c=NSClassFromString(@"MSGVoiceClipRecordingControlsViewController");
 if(!c||![obj isKindOfClass:c])return NULL;
 Ivar iv=class_getInstanceVariable(c,"_recordingUrl");
 return iv&&strcmp(ivar_getTypeEncoding(iv),"@\"NSURL\"")==0?iv:NULL;
}
static NSURL *nvOwnRecordingURL(id obj){
 Ivar iv=nvURLIvar(obj);if(!iv)return nil;
 NSURL *url=object_getIvar(obj,iv);
 if(![url isKindOfClass:NSURL.class]||!url.isFileURL)return nil;
 NSURL *resolved=url.URLByResolvingSymlinksInPath.URLByStandardizingPath;
 NSString *home=[[NSURL fileURLWithPath:NSHomeDirectory()] URLByResolvingSymlinksInPath].path;
 if(![resolved.path hasPrefix:[home stringByAppendingString:@"/"]])return nil;
 NSNumber *regular=nil,*size=nil;
 if(![resolved getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil]||!regular.boolValue)return nil;
 if(![resolved getResourceValue:&size forKey:NSURLFileSizeKey error:nil]||size.unsignedLongLongValue==0||size.unsignedLongLongValue>25*1024*1024)return nil;
 return resolved;
}
static NSDictionary *nvFingerprint(NSURL *url){
 if(!url)return nil;
 NSDictionary *a=[NSFileManager.defaultManager attributesOfItemAtPath:url.path error:nil];
 if(!a[NSFileSize]||[a[NSFileSize] unsignedLongLongValue]==0||[a[NSFileSize] unsignedLongLongValue]>25*1024*1024)return nil;
 NSData *bytes=[NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:nil];
 if(!bytes.length||bytes.length>25*1024*1024||bytes.length!=[a[NSFileSize] unsignedLongLongValue])return nil;
 unsigned char hash[CC_SHA256_DIGEST_LENGTH];CC_SHA256(bytes.bytes,(CC_LONG)bytes.length,hash);
 return @{@"size":@(bytes.length),@"digest":[NSData dataWithBytes:hash length:sizeof(hash)]};
}
static BOOL nvStopped(id obj){
 Class c=NSClassFromString(@"MSGVoiceClipRecordingControlsViewController");
 Ivar iv=c?class_getInstanceVariable(c,"_recorderController"):NULL;
 if(!iv||strcmp(ivar_getTypeEncoding(iv),"@\"MSGVoiceClipRecorderController\"")!=0)return NO;
 id recorder=object_getIvar(obj,iv);
 SEL sel=NSSelectorFromString(@"isRecording");
 return recorder&&LEMSignature(recorder,sel,0,'B',"")&&!((BOOL(*)(id,SEL))objc_msgSend)(recorder,sel);
}
static NSString *nvSourceGate(id vc,LEMVoice29State *st){
 if(!st)return @"NO_STATE";
 if(st.cancelled)return @"CANCELLED";
 if(!nvStopped(vc))return @"RECORDER_NOT_STOPPED_OR_UNAVAILABLE";
 NSURL *current=nvOwnRecordingURL(vc);if(!current)return @"SOURCE_URL_UNAVAILABLE";
 if(![current isEqual:st.source])return @"SOURCE_URL_CHANGED";
 if(![nvFingerprint(current) isEqual:st.fingerprint])return @"SOURCE_BYTES_CHANGED";
 return nil;
}
static BOOL nvSame(id vc,LEMVoice29State *st){return nvSourceGate(vc,st)==nil;}
static NSString *nvSendGate(id vc,LEMVoice29State *st){
 NSString *why=nvSourceGate(vc,st);if(why)return why;
 if(st.submitted)return @"ALREADY_SUBMITTED";
 if(st.rendering)return @"RENDERING";
 if(!st.output||!st.outputFingerprint)return @"OUTPUT_MISSING";
 if(!st.heard)return @"PREVIEW_NOT_FINISHED";
 if(st.style!=nvStyle())return @"STYLE_CHANGED";
 if(!nvURLIvar(vc))return @"URL_IVAR_MISSING";
 if(![nvFingerprint(st.output) isEqual:st.outputFingerprint])return @"OUTPUT_BYTES_CHANGED";
 return nil;
}
static void nvConfirmSend(id obj,SEL sel,IMP prior);
static void nvStop(id vc){
 LEMVoice29State *p=objc_getAssociatedObject(vc,&nvEngineKey);
 [p.player stop];p.player=nil;p.cancelled=YES;
 objc_setAssociatedObject(vc,&nvEngineKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
// Render an independent same-codec copy. Preserve source duration/sample rate/channels, leave the original intact.
static NSString *nvError(NSString *stage,NSError *err){
 return err?[NSString stringWithFormat:@"%@ (%@ %ld)",stage,err.domain,(long)err.code]:stage;
}
// Inspect only the container signature, never log a file path or any recording content.
static NSString *nvContainer(NSURL *url){
 if(!url.isFileURL)return @"unknown";
 @try{
 NSFileHandle *h=[NSFileHandle fileHandleForReadingFromURL:url error:nil];
 if(!h)return @"unknown";
 NSData *data=[h readDataOfLength:12];[h closeFile];
 if(data.length<12)return @"unknown";
 const unsigned char *p=data.bytes;
 if(!memcmp(p,"caff",4))return @"caf";
 if(!memcmp(p+4,"ftyp",4))return @"mp4";
 if(!memcmp(p,"OggS",4))return @"ogg";
 return @"unknown";
 }@catch(NSException *e){return @"unknown";}
}
// Ogg framing, RFC 3533/7845. Each packet is contained in a single page.
static void nvLE(unsigned char *p,uint64_t n,unsigned count){for(unsigned i=0;i<count;i++)p[i]=(unsigned char)(n>>(8*i));}
static BOOL nvOggPage(NSMutableData *out,const unsigned char *packet,NSUInteger length,uint32_t serial,uint32_t seq,uint64_t granule,unsigned flags){
 NSUInteger segments=length/255+1;
 if(segments>255)return NO;
 NSMutableData *page=[NSMutableData dataWithLength:27+segments+length];
 unsigned char *p=page.mutableBytes;
 memcpy(p,"OggS",4);p[5]=flags;nvLE(p+6,granule,8);nvLE(p+14,serial,4);nvLE(p+18,seq,4);p[26]=(unsigned char)segments;
 for(NSUInteger j=0;j<segments;j++)p[27+j]=(unsigned char)(j+1<segments?255:length%255);
 memcpy(p+27+segments,packet,length);
 uint32_t crc=0;
 for(NSUInteger j=0;j<page.length;j++){crc^=(uint32_t)p[j]<<24;for(int k=0;k<8;k++)crc=(crc<<1)^((crc&0x80000000u)?0x04c11db7u:0);}
 nvLE(p+22,crc,4);[out appendData:page];return YES;
}
static BOOL nvWriteOgg(AVAudioPCMBuffer *pcm,NSURL *dest,NSString *__strong *failure){
 int rate=(int)llround(pcm.format.sampleRate),channels=(int)pcm.format.channelCount;
 if((rate!=8000&&rate!=12000&&rate!=16000&&rate!=24000&&rate!=48000)||channels<1||channels>2||!pcm.floatChannelData||pcm.frameLength==0){*failure=@"PCM không phù hợp encoder Opus";return NO;}
 int rc=0;OpusEncoder *enc=opus_encoder_create(rate,channels,OPUS_APPLICATION_AUDIO,&rc);
 if(!enc||rc!=OPUS_OK){if(enc)opus_encoder_destroy(enc);*failure=@"Không mở được libopus";return NO;}
 @try{
 int lookahead=0;
 if(opus_encoder_ctl(enc,OPUS_GET_LOOKAHEAD(&lookahead))!=OPUS_OK||lookahead<0||lookahead*(48000/rate)>65535||opus_encoder_ctl(enc,OPUS_SET_BITRATE(channels==1?32000:64000))!=OPUS_OK){*failure=@"Không thiết lập được Opus";return NO;}
 uint32_t serial=arc4random(),seq=0;uint64_t scale=48000/rate;
 unsigned char head[19]={0};memcpy(head,"OpusHead",8);head[8]=1;head[9]=(unsigned char)channels;nvLE(head+10,lookahead*scale,2);nvLE(head+12,rate,4);
 unsigned char tags[24]={0};memcpy(tags,"OpusTags",8);nvLE(tags+8,8,4);memcpy(tags+12,"LEMVoice",8);
 NSMutableData *out=[NSMutableData data];
 if(!nvOggPage(out,head,sizeof(head),serial,seq++,0,2)||!nvOggPage(out,tags,sizeof(tags),serial,seq++,0,0)){*failure=@"Không tạo được header Ogg";return NO;}
 int frame=rate/50;float samples[1920];unsigned char packet[4000];
 uint64_t total=(uint64_t)pcm.frameLength+lookahead;
 NSTimeInterval deadline=NSProcessInfo.processInfo.systemUptime+10;
 for(uint64_t pos=0;pos<total;pos+=frame){
 if(NSProcessInfo.processInfo.systemUptime>deadline){*failure=@"Mã hóa Opus quá thời gian";return NO;}
 for(int i=0;i<frame;i++)for(int c=0;c<channels;c++){uint64_t at=pos+i;float v=at<pcm.frameLength?pcm.floatChannelData[c][at]:0;samples[i*channels+c]=isfinite(v)?fmaxf(-1,fminf(1,v)):0;}
 int n=opus_encode_float(enc,samples,frame,packet,sizeof(packet));
 BOOL last=pos+frame>=total;uint64_t granule=(last?total:pos+frame)*scale;
 if(n<=0||!nvOggPage(out,packet,n,serial,seq++,granule,last?4:0)){*failure=@"Mã hóa hoặc đóng gói Ogg thất bại";return NO;}
 }
 NSError *err=nil;if(![out writeToURL:dest options:NSDataWritingAtomic error:&err]){*failure=nvError(@"Ghi Ogg thất bại",err);return NO;}
 return YES;
 }@finally{opus_encoder_destroy(enc);}
}

static BOOL nvRender(NSURL *source,NSURL *dest,NSInteger style,NSString *__strong *failure,void(^stage)(NSString *)){
 @autoreleasepool{
 @try{
 stage(@"Đọc bản ghi");
 NSError *err=nil;
 AVAudioFile *file=[[AVAudioFile alloc]initForReading:source commonFormat:AVAudioPCMFormatFloat32 interleaved:NO error:&err];
 if(!file){*failure=nvError(@"Không mở được file nguồn",err);return NO;}
 AVAudioFormat *fmt=file.processingFormat;
 const AudioStreamBasicDescription *asbd=file.fileFormat.streamDescription;
 if(!asbd||!fmt||fmt.sampleRate<8000||fmt.sampleRate>48000||fmt.channelCount<1||fmt.channelCount>2||file.length<=0||file.length/fmt.sampleRate>60){
 *failure=@"Nguồn không hợp lệ hoặc quá 60 giây";return NO;}
 AudioFormatID codec=asbd->mFormatID;
 if(codec!=kAudioFormatOpus&&codec!=kAudioFormatMPEG4AAC){*failure=[NSString stringWithFormat:@"Codec nguồn chưa hỗ trợ (%08x)",(unsigned)codec];return NO;}
 NSString *container=nvContainer(source);
 if(![container isEqual:@"caf"]&&![container isEqual:@"mp4"]&&![container isEqual:@"ogg"]){*failure=[@"Chưa hỗ trợ vỏ file " stringByAppendingString:container];return NO;}
 BOOL ogg=[container isEqual:@"ogg"];
 if(ogg&&codec!=kAudioFormatOpus){*failure=@"Ogg không chứa Opus";return NO;}
 stage([NSString stringWithFormat:@"Nguồn %@ / %@",codec==kAudioFormatOpus?@"Opus":@"AAC",container]);
 AVAudioFramePosition target=file.length;
 if(target>UINT32_MAX){*failure=@"Bản ghi quá dài";return NO;}
 AVAudioPCMBuffer *input=[[AVAudioPCMBuffer alloc]initWithPCMFormat:fmt frameCapacity:(AVAudioFrameCount)target];
 err=nil;
 if(!input||![file readIntoBuffer:input error:&err]||input.frameLength==0){*failure=nvError(@"Giải mã PCM thất bại",err);return NO;}
 target=input.frameLength;file=nil;
 stage(@"Đã giải mã PCM");
 if(style>0&&style<4){
 if(!ogg||fmt.channelCount!=1||fmt.sampleRate<16000||target>15*fmt.sampleRate||!input.floatChannelData){*failure=@"Preset WORLD chỉ hỗ trợ Ogg Opus mono từ 0,25 đến 15 giây; dùng preset Beta 33 cho bản dài";return NO;}
 stage(@"WORLD: phân tích cao độ và âm sắc");
 const double pitchFactors[]={1.0,1.32,1.49,1.20},formantFactors[]={1.0,1.12,1.18,1.08};
 AVAudioPCMBuffer *converted=[[AVAudioPCMBuffer alloc]initWithPCMFormat:fmt frameCapacity:(AVAudioFrameCount)target];
 if(!converted||!converted.floatChannelData||!lem_world_voice(input.floatChannelData[0],converted.floatChannelData[0],(int)target,(int)llround(fmt.sampleRate),pitchFactors[style],formantFactors[style])){*failure=@"WORLD chưa xử lý được bản này; thử preset Beta 33";return NO;}
 converted.frameLength=(AVAudioFrameCount)target;
 stage(@"Mã hóa Ogg Opus");
 if(!nvWriteOgg(converted,dest,failure))return NO;
 stage(@"Xác minh file WORLD");
 err=nil;AVAudioFile *verify=[[AVAudioFile alloc]initForReading:dest error:&err];
 const AudioStreamBasicDescription *outFmt=verify.fileFormat.streamDescription;
 if(!verify||err||!outFmt||outFmt->mFormatID!=kAudioFormatOpus||![nvContainer(dest) isEqual:@"ogg"]||verify.processingFormat.channelCount!=fmt.channelCount||fabs(verify.processingFormat.sampleRate-fmt.sampleRate)>1||fabs(verify.length/verify.processingFormat.sampleRate-target/fmt.sampleRate)>.12){*failure=nvError(@"File WORLD không đạt kiểm tra định dạng",err);return NO;}
 return YES;
 }
 AVAudioEngine *engine=[AVAudioEngine new];AVAudioPlayerNode *node=[AVAudioPlayerNode new];AVAudioUnitTimePitch *pitch=[AVAudioUnitTimePitch new];pitch.pitch=style==4?650:style==5?-300:400;pitch.rate=1;
 [engine attachNode:node];[engine attachNode:pitch];
 [engine connect:node to:pitch format:fmt];[engine connect:pitch to:engine.mainMixerNode format:fmt];
 err=nil;
 if(![engine enableManualRenderingMode:AVAudioEngineManualRenderingModeOffline format:fmt maximumFrameCount:4096 error:&err]){
 *failure=nvError(@"Không mở được chế độ offline",err);return NO;}
 stage(@"Khởi động render");
 err=nil;
 if(![engine startAndReturnError:&err]){*failure=nvError(@"Không khởi động được engine",err);return NO;}
 // Use a decoded buffer, not an asynchronous compressed-file schedule.
 [node scheduleBuffer:input completionHandler:nil];[node play];
 // Ask the system encoder to preserve codec, sample rate and channel count.
 NSDictionary *settings=@{AVFormatIDKey:@(codec),AVSampleRateKey:@(fmt.sampleRate),AVNumberOfChannelsKey:@(fmt.channelCount)};
 stage([NSString stringWithFormat:@"Mở encoder %@ / %@",codec==kAudioFormatOpus?@"Opus":@"AAC",container]);err=nil;
 AVAudioFile *writer=ogg?nil:[[AVAudioFile alloc]initForWriting:dest settings:settings commonFormat:AVAudioPCMFormatFloat32 interleaved:NO error:&err];
 AVAudioPCMBuffer *rendered=ogg?[[AVAudioPCMBuffer alloc]initWithPCMFormat:fmt frameCapacity:(AVAudioFrameCount)target]:nil;
 if((ogg&&!rendered)||(!ogg&&!writer)){[node stop];[engine stop];*failure=nvError(@"Không mở được encoder cùng định dạng nguồn",err);return NO;}
 AVAudioPCMBuffer *buf=[[AVAudioPCMBuffer alloc]initWithPCMFormat:engine.manualRenderingFormat frameCapacity:engine.manualRenderingMaximumFrameCount];
 AVAudioFramePosition written=0;NSUInteger stalled=0;BOOL ok=buf!=nil;
 NSTimeInterval deadline=NSProcessInfo.processInfo.systemUptime+12;
 stage(@"Render cao độ");
 while(ok&&written<target){
 if(NSProcessInfo.processInfo.systemUptime>deadline){*failure=@"Render quá thời gian";ok=NO;break;}
 AVAudioFrameCount count=(AVAudioFrameCount)MIN((AVAudioFramePosition)buf.frameCapacity,target-written);
 err=nil;AVAudioEngineManualRenderingStatus status=[engine renderOffline:count toBuffer:buf error:&err];
 if(status==AVAudioEngineManualRenderingStatusSuccess&&buf.frameLength>0){
 if(buf.frameLength>target-written){*failure=@"Render vượt số mẫu";ok=NO;break;}
 if(ogg){if(!buf.floatChannelData||!rendered.floatChannelData){*failure=@"PCM không tương thích";ok=NO;break;}for(unsigned c=0;c<fmt.channelCount;c++)memcpy(rendered.floatChannelData[c]+written,buf.floatChannelData[c],buf.frameLength*sizeof(float));}
 else if(![writer writeFromBuffer:buf error:&err]){*failure=nvError(@"Ghi audio thất bại",err);ok=NO;break;}written+=buf.frameLength;stalled=0;
 }else if(status==AVAudioEngineManualRenderingStatusCannotDoInCurrentContext||status==AVAudioEngineManualRenderingStatusInsufficientDataFromInputNode){if(++stalled>80){*failure=[NSString stringWithFormat:@"Render không có mẫu (%ld)",(long)status];ok=NO;}}
 else {*failure=nvError([NSString stringWithFormat:@"Render lỗi (%ld)",(long)status],err);ok=NO;}
 }
 [node stop];[engine stop];writer=nil;
 if(!ok||written!=target){if(!*failure)*failure=@"Render không hoàn thành";return NO;}
 if(ogg){rendered.frameLength=(AVAudioFrameCount)written;stage(@"Mã hóa Opus và đóng gói Ogg");if(!nvWriteOgg(rendered,dest,failure))return NO;}
 stage(@"Xác minh codec, vỏ file và thời lượng");err=nil;
 AVAudioFile *verify=[[AVAudioFile alloc]initForReading:dest error:&err];
 double seconds=verify&&verify.processingFormat.sampleRate>0?verify.length/verify.processingFormat.sampleRate:0;
 const AudioStreamBasicDescription *outFmt=verify.fileFormat.streamDescription;
 if(!verify||err||!outFmt||fabs(seconds-target/fmt.sampleRate)>.12||outFmt->mFormatID!=codec||![nvContainer(dest) isEqual:container]||verify.processingFormat.channelCount!=fmt.channelCount||fabs(verify.processingFormat.sampleRate-fmt.sampleRate)>1){
 *failure=nvError(@"Không xác minh được định dạng hoặc thời lượng đầu ra",err);return NO;}
 return YES;
 }@catch(NSException *e){*failure=[NSString stringWithFormat:@"Ngoại lệ bộ xử lý (%@)",e.name];return NO;}
 }
}
static void nvPlayRendered(UIViewController *vc,LEMVoice29State *st){
 if(!nvSame(vc,st)||!st.output||st.submitted||![nvFingerprint(st.output) isEqual:st.outputFingerprint])return;
 [st.player stop];st.heard=NO;
 NSError *err=nil;st.player=[[AVAudioPlayer alloc]initWithContentsOfURL:st.output error:&err];st.player.delegate=st;
 if(err||![st.player play]){nvEffectState=@"Không phát được file đã xuất";nvAlert(vc,@"Chưa nghe được",nvEffectState);return;}
 nvEffectState=@"Đang nghe chính file sẽ thử gửi";
 __weak LEMVoice29State *w=st;
 UIAlertController *a=[UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Nghe bản đã chỉnh • %@",nvStyleNames()[st.style]] message:@"Đây là file đã xử lý, không phải hiệu ứng phát tạm. Hãy nghe hết, sau đó bấm gửi. Khi thử, báo người nhận đây là giọng đã chỉnh." preferredStyle:UIAlertControllerStyleAlert];
 [a addAction:[UIAlertAction actionWithTitle:@"Đóng" style:UIAlertActionStyleCancel handler:nil]];
 [a addAction:[UIAlertAction actionWithTitle:@"Dừng nghe" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){[w.player stop];w.heard=NO;w.sendAction.enabled=NO;}]];
 __weak UIViewController *owner=vc;
 __weak UIAlertController *preview=a;
 UIAlertAction *sendAction=[UIAlertAction actionWithTitle:@"Gửi voice đã nghe" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){
   UIViewController *v=owner;LEMVoice29State *state=w;
   if(!v||!state||objc_getAssociatedObject(v,&nvEngineKey)!=state||!state.heard||!nvNativeSend)return;
   void (^confirm)(void)=^{if(v.viewIfLoaded.window&&!v.presentedViewController&&objc_getAssociatedObject(v,&nvEngineKey)==state)nvConfirmSend(v,NSSelectorFromString(@"_HandleSend"),nvNativeSend);};
   if(v.presentedViewController==preview)[v dismissViewControllerAnimated:YES completion:confirm];else dispatch_async(dispatch_get_main_queue(),confirm);
 }];
 sendAction.enabled=st.heard;st.sendAction=sendAction;[a addAction:sendAction];
 [vc presentViewController:a animated:YES completion:nil];
}
static void nvFinishRender(UIViewController *vc,LEMVoice29State *st,BOOL ok,NSString *failure){
 if(!vc||objc_getAssociatedObject(vc,&nvEngineKey)!=st||!st.rendering)return;
 st.rendering=NO;
 if(!ok||!nvSame(vc,st)||![MSGPPrefs.shared boolForKey:NV]){
 nvRenderErrors++;nvRenderState=failure?:@"Bản ghi thay đổi hoặc đã hủy";nvEffectState=nvRenderState;
 UIAlertController *progress=st.progress;
 void (^report)(void)=^{nvStop(vc);nvAlert(vc,@"Không xử lý được",nvRenderState);};
 if(progress&&vc.presentedViewController==progress)[progress dismissViewControllerAnimated:YES completion:report];else report();
 return;
 }
 st.outputFingerprint=nvFingerprint(st.output);
 if(!st.outputFingerprint){nvStop(vc);nvAlert(vc,@"Không xử lý được",@"Không xác minh được bản xuất.");return;}
 nvRendered++;nvRenderState=@"Đã xuất và kiểm tra audio cùng codec/vỏ file";nvEffectState=nvRenderState;
 UIAlertController *progress=st.progress;
 void (^play)(void)=^{if(objc_getAssociatedObject(vc,&nvEngineKey)==st&&nvSame(vc,st)&&!vc.presentedViewController)nvPlayRendered(vc,st);};
 if(progress&&vc.presentedViewController==progress)[progress dismissViewControllerAnimated:YES completion:play];else play();
}
static void nvPreview(id obj){
 if(!NSThread.isMainThread)return;
 UIViewController *vc=obj;if(!vc.viewIfLoaded.window||vc.presentedViewController)return;
 LEMVoice29State *st=objc_getAssociatedObject(vc,&nvEngineKey);
 if(st.submitted)return;
 if(st.rendering){nvAlert(vc,@"Đang xử lý",nvRenderState);return;}
 if(nvSame(vc,st)&&st.output&&st.style==nvStyle()){nvPlayRendered(vc,st);return;}
 nvStop(vc);
 NSURL *source=nvOwnRecordingURL(vc);NSDictionary *fp=nvFingerprint(source);
 if(!source||!fp||!nvStopped(vc)){nvRenderState=@"Bản ghi chưa dừng hoặc không xác minh được file";nvEffectState=nvRenderState;nvAlert(vc,@"Chưa thể xử lý",nvRenderState);return;}
 NSString *container=nvContainer(source);
 nvContainerState=container;
 NSString *ext=[container isEqual:@"ogg"]?@"ogg":([container isEqual:@"caf"]?@"caf":([container isEqual:@"mp4"]?@"mp4":nil));
 if(!ext){nvRenderErrors++;nvRenderState=[@"Chưa hỗ trợ vỏ file " stringByAppendingString:container];nvEffectState=nvRenderState;nvAlert(vc,@"Chưa xử lý được",nvRenderState);return;}
 st=[LEMVoice29State new];st.source=source;st.fingerprint=fp;st.rendering=YES;st.style=nvStyle();
 st.output=[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"LEM-Voice9-%@.%@",NSUUID.UUID.UUIDString,ext]]];
 objc_setAssociatedObject(vc,&nvEngineKey,st,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
 nvRenderAttempts++;nvRenderState=@"Bắt đầu";nvEffectState=@"Đang xuất file";
 __weak UIViewController *w=vc;
 UIAlertController *a=[UIAlertController alertControllerWithTitle:@"Đang đổi giọng" message:@"Bắt đầu xử lý trên máy. Sẽ tự phát khi hoàn thành." preferredStyle:UIAlertControllerStyleAlert];
 st.progress=a;
 [a addAction:[UIAlertAction actionWithTitle:@"Hủy xử lý" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x){UIViewController *v=w;if(v&&objc_getAssociatedObject(v,&nvEngineKey)==st){nvRenderState=@"Người dùng hủy";nvStop(v);}}]];
 [vc presentViewController:a animated:YES completion:nil];
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
 __strong NSString *failure=nil;
 BOOL ok=nvRender(st.source,st.output,st.style,&failure,^(NSString *stage){
 dispatch_async(dispatch_get_main_queue(),^{UIViewController *v=w;if(v&&objc_getAssociatedObject(v,&nvEngineKey)==st&&st.rendering){nvRenderState=stage;st.progress.message=stage;}});
 });
 dispatch_async(dispatch_get_main_queue(),^{
 UIViewController *v=w;
 if(!v||objc_getAssociatedObject(v,&nvEngineKey)!=st||!st.rendering){[NSFileManager.defaultManager removeItemAtURL:st.output error:nil];return;}
 nvFinishRender(v,st,ok,failure);
 });
 });
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW,18*NSEC_PER_SEC),dispatch_get_main_queue(),^{
 UIViewController *v=w;if(v&&objc_getAssociatedObject(v,&nvEngineKey)==st&&st.rendering)nvFinishRender(v,st,NO,[@"Quá thời gian tại: " stringByAppendingString:nvRenderState]);
 });
}
static void nvConfirmSend(id obj,SEL sel,IMP prior){
 UIViewController *vc=obj;if(!NSThread.isMainThread||!vc.viewIfLoaded.window||vc.presentedViewController)return;
 LEMVoice29State *st=objc_getAssociatedObject(vc,&nvEngineKey);
 if(st.submitted)return;
 NSString *failure=nvSendGate(vc,st);
 nvGateState=failure?:@"PASS trước xác nhận";
 if(failure){nvBlocked++;nvSendState=[@"Chặn gửi: " stringByAppendingString:failure];
 nvAlert(vc,@"Chưa gửi",[NSString stringWithFormat:@"Điều kiện chưa đạt: %@. Không tự gửi giọng thật. Bấm Play lại nếu bản ghi thay đổi.",failure]);return;
 }
 UIAlertController *a=[UIAlertController alertControllerWithTitle:@"Thử gửi voice đã chỉnh?" message:@"Sẽ đưa đúng file cùng định dạng đã nghe vào đường gửi Messenger gốc. Đây là bản thử nghiệm; chưa xác nhận người nhận nghe đúng. Chỉ thử trong chat của mình hoặc người biết đây là giọng đã chỉnh. Sóng âm giữ từ bản gốc." preferredStyle:UIAlertControllerStyleAlert];
 __weak UIViewController *w=vc;
 [a addAction:[UIAlertAction actionWithTitle:@"Gửi thử • đã báo người nhận" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){
 UIViewController *v=w;Ivar iv=nvURLIvar(v);
 NSString *reason=(!v.viewIfLoaded.window?@"CONTROLLER_NOT_VISIBLE":(![MSGPPrefs.shared boolForKey:NV]?@"FEATURE_OFF":(objc_getAssociatedObject(v,&nvEngineKey)!=st?@"STATE_REPLACED":nvSendGate(v,st))));
 nvGateState=reason?:@"PASS sau xác nhận";
 if(reason||!iv){nvBlocked++;nvSendState=[@"Chặn sau xác nhận: " stringByAppendingString:reason?:@"URL_IVAR_MISSING"];return;}
 // Binary confirmed the native send completion reads _recordingUrl, _recordingDuration and _waveformAmplitudes.
 // Leave the replacement URL in the controller for the asynchronous native send; never overwrite original bytes.
 @try{
 object_setIvar(v,iv,st.output);
 if(![object_getIvar(v,iv) isEqual:st.output]){object_setIvar(v,iv,st.source);nvBlocked++;nvEffectState=@"Không gán được URL";return;}
 st.submitted=YES;[st.player stop];nvHandedOff++;
 nvSendState=@"Đã chuyển URL audio đã chỉnh vào đường gửi • chưa xác minh đầu nhận";
 ((void(*)(id,SEL))prior)(v,sel);
 }@catch(NSException *e){nvEffectState=@"Luồng gửi gặp lỗi • không tự thử lại";if(!st.submitted)object_setIvar(v,iv,st.source);}
 }]];
 [a addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];[vc presentViewController:a animated:YES completion:nil];
}
static void nvInstallPreview(void){
 Class c=NSClassFromString(@"MSGVoiceClipRecordingControlsViewController");
 SEL play=NSSelectorFromString(@"_HandlePlay"),send=NSSelectorFromString(@"_HandleSend");
 Method pm=c?class_getInstanceMethod(c,play):NULL,sm=c?class_getInstanceMethod(c,send):NULL;
 if(nvPlayReady||nvSendReady||!exactMethod(pm,0,'v',"")||!exactMethod(sm,0,'v',""))return;
 IMP originalSend=method_getImplementation(sm),originalPlay=method_getImplementation(pm);nvNativeSend=originalSend;
 nvSendReady=installIMP(c,send,imp_implementationWithBlock(^(id obj){if([MSGPPrefs.shared boolForKey:NV]){if(nvPlayReady)nvConfirmSend(obj,send,originalSend);else nvAlert(obj,@"Voice chưa sẵn sàng",@"Không tự gửi giọng gốc. Tắt Voice Effects để trở về cách gửi thường.");return;}((void(*)(id,SEL))originalSend)(obj,send);}),sm);
 if(!nvSendReady)return;
 nvPlayReady=installIMP(c,play,imp_implementationWithBlock(^(id obj){if([MSGPPrefs.shared boolForKey:NV]&&nvSendReady){nvPreview(obj);return;}((void(*)(id,SEL))originalPlay)(obj,play);}),pm);
 SEL leave=@selector(viewWillDisappear:);Method lm=class_getInstanceMethod(c,leave);
 if(exactMethod(lm,1,'v',"B")){IMP old=method_getImplementation(lm);installIMP(c,leave,imp_implementationWithBlock(^(id obj,BOOL anim){if([obj isMovingFromParentViewController]||[obj isBeingDismissed]||[[obj navigationController] isBeingDismissed]){nvResetState=@"viewWillDisappear: leaving";nvStop(obj);}((void(*)(id,SEL,BOOL))old)(obj,leave,anim);}),lm);}
 for(NSString *name in @[@"_HandleCancel",@"_HandleReset",@"_HandleAddRecording"]){
 SEL sel=NSSelectorFromString(name);Method m=class_getInstanceMethod(c,sel);if(!exactMethod(m,0,'v',""))continue;
 IMP old=method_getImplementation(m);installIMP(c,sel,imp_implementationWithBlock(^(id obj){nvResetState=NSStringFromSelector(sel);nvStop(obj);((void(*)(id,SEL))old)(obj,sel);}),m);
 }
 // Delete only our stale temporary copies, not any Messenger recording.
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
 NSURL *dir=[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES];
 for(NSURL *u in [NSFileManager.defaultManager contentsOfDirectoryAtURL:dir includingPropertiesForKeys:@[NSURLContentModificationDateKey] options:0 error:nil]){
 if(!([u.lastPathComponent hasPrefix:@"LEM-Voice29-"]&&[u.pathExtension isEqual:@"m4a"])&&!([u.lastPathComponent hasPrefix:@"LEM-Voice9-"]&&[@[@"caf",@"mp4",@"ogg"] containsObject:u.pathExtension]))continue;
 NSDate *date=nil;[u getResourceValue:&date forKey:NSURLContentModificationDateKey error:nil];
 if(date&&[date timeIntervalSinceNow]<-172800)[NSFileManager.defaultManager removeItemAtURL:u error:nil];
 }
 });
}

static void nvEvent(NSString *name){
 if(![MSGPPrefs.shared boolForKey:NV])return;
 void (^work)(void)=^{nvCounts[name]=@([nvCounts[name] unsignedIntegerValue]+1);};
 if(NSThread.isMainThread)work();else dispatch_async(dispatch_get_main_queue(),work);
}
static void nvObserveAsset(id info){
 if(![MSGPPrefs.shared boolForKey:NV])return;
 @try{
 BOOL expected=[info isKindOfClass:NSClassFromString(@"MSGVoiceClipAssetInfo")];
 if(!expected){dispatch_async(dispatch_get_main_queue(),^{nvAssetState=@"Asset không đúng lớp dự kiến";});return;}
 id url=LEMGet(info,@"assetURL");
 BOOL local=[url isKindOfClass:NSURL.class]&&[(NSURL *)url isFileURL];
 BOOL hasWave=LEMGet(info,@"waveformData")!=nil;
 SEL d=NSSelectorFromString(@"durationSeconds");
 BOOL hasDuration=LEMSignature(info,d,0,'d',"");
 double duration=hasDuration?((double(*)(id,SEL))objc_msgSend)(info,d):0;
 // Do not read audio or log any path, identifier or message content.
 NSString *state=[NSString stringWithFormat:@"Lớp đúng: Có • File cục bộ: %@ • Sóng âm: %@ • Thời lượng hợp lệ: %@",local?@"Có":@"Không",hasWave?@"Có":@"Không",(hasDuration&&duration>0&&duration<86400)?@"Có":@"Không"];
 dispatch_async(dispatch_get_main_queue(),^{nvAssetState=state;});
 }@catch(NSException *e){dispatch_async(dispatch_get_main_queue(),^{nvAssetState=@"Getter không tương thích";});}
}
static void nvHook(NSString *className,NSString *methodName,NSString *label,BOOL takesObject,BOOL asset){
 Class c=NSClassFromString(className);SEL sel=NSSelectorFromString(methodName);
 Method m=c?class_getInstanceMethod(c,sel):NULL;
 if([nvInstalled containsObject:label]||!exactMethod(m,takesObject?1:0,'v',takesObject?"@":""))return;
 IMP prior=method_getImplementation(m);IMP replacement;
 if(takesObject)replacement=imp_implementationWithBlock(^(id obj,id arg){nvEvent(label);if(asset)nvObserveAsset(arg);((void(*)(id,SEL,id))prior)(obj,sel,arg);});
 else replacement=imp_implementationWithBlock(^(id obj){nvEvent(label);((void(*)(id,SEL))prior)(obj,sel);});
 if(installIMP(c,sel,replacement,m)&&method_getImplementation(class_getInstanceMethod(c,sel))==replacement){[nvInstalled addObject:label];nvCounts[label]=@0;nvReady=YES;}
}
NSString *LEMVoiceReport(void){
 NSMutableArray *lines=[NSMutableArray arrayWithArray:@[@"LEM Beta 9.1 • Voice Effects Pro", [NSString stringWithFormat:@"Chẩn đoán: %@",[MSGPPrefs.shared boolForKey:NV]?@"Bật":@"Tắt"],[NSString stringWithFormat:@"Hook cài: %lu",(unsigned long)nvInstalled.count]]];
 for(NSString *name in nvInstalled)[lines addObject:[NSString stringWithFormat:@"%@: %@",name,nvCounts[name]?:@0]];
 [lines addObject:[NSString stringWithFormat:@"Native Play: %@ • Native Send: %@",nvPlayReady?@"YES":@"NO",nvSendReady?@"YES":@"NO"]];
 [lines addObject:[@"Asset: " stringByAppendingString:nvAssetState]];
 [lines addObject:[@"Kiểu giọng: " stringByAppendingString:nvStyleNames()[nvStyle()]]];
 [lines addObject:[@"Hiệu ứng: " stringByAppendingString:nvEffectState]];
 [lines addObject:[@"Xuất âm thanh: " stringByAppendingString:nvRenderState]];
 [lines addObject:[@"Vỏ file nguồn: " stringByAppendingString:nvContainerState]];
 [lines addObject:[@"Gửi: " stringByAppendingString:nvSendState]];
 [lines addObject:[@"Send gate: " stringByAppendingString:nvGateState]];
 [lines addObject:[@"Reset cuối: " stringByAppendingString:nvResetState]];
 [lines addObject:[NSString stringWithFormat:@"Lần xử lý: %lu • Lỗi: %lu",(unsigned long)nvRenderAttempts,(unsigned long)nvRenderErrors]];
 [lines addObject:[NSString stringWithFormat:@"Xuất audio: %lu • Nghe hết: %lu • Chuyển đường gửi: %lu • Chặn: %lu",(unsigned long)nvRendered,(unsigned long)nvListened,(unsigned long)nvHandedOff,(unsigned long)nvBlocked]];
 [lines addObject:@"Không ghi âm vào log. Chuyển đường gửi không chứng minh bên nhận đã nhận đúng."];
 return [lines componentsJoinedByString:@"\n"];
}
void LEMVoiceInfo(UIViewController *vc){
 UIAlertController *a=[UIAlertController alertControllerWithTitle:@"Kiểm tra luồng voice gốc" message:[LEMVoiceReport() stringByAppendingString:@"\n\nBật gửi thử voice đã chỉnh, ghi âm, dừng, bấm Play để xuất audio cùng định dạng. Nghe hết rồi gửi thử trong chat của mình hoặc người đã biết giọng được chỉnh. Kiểm tra bản đã nhận."] preferredStyle:UIAlertControllerStyleAlert];
 [a addAction:[UIAlertAction actionWithTitle:@"Sao chép chẩn đoán" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){UIPasteboard.generalPasteboard.string=LEMVoiceReport();}]];
 [a addAction:[UIAlertAction actionWithTitle:@"Đặt lại chỉ số" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x){for(NSString *k in nvInstalled)nvCounts[k]=@0;nvAssetState=@"Chưa có asset";}]];
 [a addAction:[UIAlertAction actionWithTitle:@"Đóng" style:UIAlertActionStyleCancel handler:nil]];[vc presentViewController:a animated:YES completion:nil];
}
static void installNativeVoice(void){
 if(nvPlayReady&&nvSendReady)return;
 if(!nvInstalled)nvInstalled=[NSMutableArray new];if(!nvCounts)nvCounts=[NSMutableDictionary new];
 if(!NSClassFromString(@"MSGVoiceClipRecordingControlsViewController"))return;
 NSString *creation=@"MSGVoiceClipCreationViewController",*controls=@"MSGVoiceClipRecordingControlsViewController";
 nvHook(creation,@"presentRecordingControlsWithAssetInfo:",@"A • Nhận asset",YES,YES);
 nvHook(creation,@"voiceClipCreationViewDidTapPause:",@"A • Dừng",YES,NO);
 nvHook(creation,@"voiceClipCreationViewDidTapInlinePreviewPlay:",@"A • Nghe thử",YES,NO);
 nvHook(creation,@"voiceClipCreationViewDidTapSend:",@"A • Gửi",YES,NO);
 nvHook(controls,@"viewDidLoad",@"B • Mở điều khiển",NO,NO);
 nvHook(controls,@"_HandleStopRecording",@"B • Dừng",NO,NO);
 nvHook(controls,@"_HandlePlay",@"B • Nghe thử",NO,NO);
 nvHook(controls,@"_HandleSend",@"B • Gửi",NO,NO);
 nvHook(controls,@"_HandleCancel",@"B • Hủy",NO,NO);
 nvInstallPreview();
}


void LEMVoiceChooseStyle(UIViewController *vc){
 UIAlertController *a=[UIAlertController alertControllerWithTitle:@"Voice Effects Pro" message:@"Chọn hiệu ứng giọng của chính anh. WORLD đổi cao độ và âm sắc bằng DSP ngoại tuyến, không phải mô hình AI. Khi thử gửi, báo người nhận rằng giọng đã chỉnh." preferredStyle:UIAlertControllerStyleAlert];
 NSArray *names=nvStyleNames();
 for(NSUInteger i=0;i<names.count;i++){
   NSString *title=i==(NSUInteger)nvStyle()?[NSString stringWithFormat:@"✓ %@",names[i]]:names[i];
   [a addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){[MSGPPrefs.shared setDouble:(double)i forKey:NVStyle];[MSGPPrefs.shared commit];}]];
 }
 [a addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];
 [vc presentViewController:a animated:YES completion:nil];
}
__attribute__((constructor)) static void LEMVoiceBoot(void){ if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.facebook.Messenger"]) return; /* app-only: never run in appex/widget */

 dispatch_async(dispatch_get_main_queue(),^{
  installNativeVoice();
  for(NSNumber *delay in @[@2,@8,@20])dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(delay.doubleValue*NSEC_PER_SEC)),dispatch_get_main_queue(),^{installNativeVoice();});
 });
}
