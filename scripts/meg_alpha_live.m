function result = meg_alpha_live(source, cfg)
% MEG_ALPHA_LIVE  即時 MEG 波形、個人化 Alpha 門檻與中文語音回饋
%   meg_alpha_live('voicetest')                         % 依序試聽睜眼、閉眼
%   meg_alpha_live('demo')                              % 合成波形排練
%   meg_alpha_live('selftest')                          % 無聲數值自測
%   r = meg_alpha_live('buffer://實際主機:1972', cfg);    % 現場串流
%
% 在 Windows MATLAB 將 FieldTrip 主目錄加入路徑，將本檔放在目前資料夾。
% 預設為四個 Neuromag 306 枕區磁力計。先對照 console 的通道與壞道表。
% cfg.channels        同類型、同單位的後頭部感測器標籤 (cell array)
% cfg.displayChannels 左側原始波形標籤，預設與分析通道相同；可另含觸發通道
% 第一組睜眼、閉眼各 30 秒，用於估計門檻。第二組同樣各 30 秒，用於驗證。
% cfg.soundEnabled    true/false，控制語音。預設使用 Windows 中文語音，優先臺灣華語。
% cfg.openWav         選填，真人錄音「眼睛睜開」的 WAV 完整路徑
% cfg.closedWav       選填，真人錄音「眼睛閉上」的 WAV 完整路徑，兩個檔案請一起指定
% cfg.feedbackFcn     @(state) ... 自訂回饋，state 為 'open' 或 'closed'
% cfg.maxPeakToPeak   每個分析通道允許的峰峰值，單位沿用串流；預設 Inf
% r 包含最近一次校正的逐窗 dB 值、訓練中位數、門檻與保留段驗證結果。
% 回饋執行期間關閉視窗可結束。程式只讀取 buffer，聲音從 Windows 輸出。
%
% References: fieldtriptoolbox.org/example/realtime/ and
% fieldtriptoolbox.org/development/realtime/buffer_matlab/

if nargin < 1, source = 'demo'; end
if nargin < 2, cfg = struct(); end
source = char(source);
if strcmpi(source,'voicetest')
    % The headphone check can run before FieldTrip or the MEG console starts.
    players = voicePlayers(cfg);
    playblocking(players{1});
    pause(0.45);
    playblocking(players{2});
    result = true;
    return
end
assert(exist('ft_defaults', 'file') ~= 0, '請先將 FieldTrip 主目錄加入 MATLAB path。');
ft_defaults;
if strcmpi(source, 'selftest')
    result = selfTest();
    return
end
demo = strcmpi(source, 'demo');
assert(demo || strncmpi(source, 'buffer://', 9), '請指定 buffer://主機:埠、demo、voicetest 或 selftest。');
if ~isfield(cfg, 'channels')
    cfg.channels = {'MEG2041','MEG2111','MEG2031','MEG2121'};
end
if ~isfield(cfg, 'displayChannels'), cfg.displayChannels = cfg.channels; end
if ~isfield(cfg, 'soundEnabled'), cfg.soundEnabled = true; end
if ~isfield(cfg, 'feedbackFcn'), cfg.feedbackFcn = []; end
if ~isfield(cfg, 'maxPeakToPeak'), cfg.maxPeakToPeak = Inf; end
assert(isempty(cfg.feedbackFcn) || isa(cfg.feedbackFcn,'function_handle'), 'feedbackFcn 必須為 function handle。');
validateattributes(cfg.maxPeakToPeak, {'numeric'}, {'real','scalar','positive','nonnan'});
cfg.channels = cellstr(string(cfg.channels));
cfg.displayChannels = cellstr(string(cfg.displayChannels));

% Prepare speech before reading the initial sample counter or starting the demo clock.
players = {};
if cfg.soundEnabled && isempty(cfg.feedbackFcn)
    players = voicePlayers(cfg);
end

if demo
    hdr.label = cfg.channels(:);
    hdr.chanunit = repmat({'fT'}, size(hdr.label));
    hdr.Fs = 250;
    hdr.nSamples = 0;
    hdr.nTrials = 1;
    noise = RandStream('mt19937ar','Seed',24);
    modeLabel = '模擬 MEG';
else
    try
        hdr = ft_read_header(source, 'retry', false);
    catch cause
        error('無法讀取 %s。請確認 buffer 位址、連接埠及 acquisition 已開始。FieldTrip: %s',source,cause.message);
    end
    modeLabel = '即時 MEG';
end
assert(hdr.nTrials == 1, '需要連續串流 (nTrials = 1)。');
fs = double(hdr.Fs);
assert(isscalar(fs) && isfinite(fs) && fs>26, '8–13 Hz Alpha 分析需要 Fs > 26 Hz。');
roi = matchChannels(cfg.channels, hdr.label);
view = matchChannels(cfg.displayChannels, hdr.label);
readIdx = unique([roi(:); view(:)])';
[~, roiRow] = ismember(roi, readIdx);
[~, viewRow] = ismember(view, readIdx);
units = headerText(hdr,'chanunit');
types = headerText(hdr,'chantype');
checkSensors(hdr.label(roi), units(roi), types(roi));
fprintf('%s | %.6g Hz | Alpha channels: %s\n', modeLabel, fs, strjoin(hdr.label(roi),', '));

plan = calibrationPlan(fs);
nwin = plan.windowSamples;
hop = round(0.25*fs);
capacity = round(6*fs);
winTime = (0:nwin-1)/fs;
blockScores = nan(plan.windows,numel(plan.labels));
model = struct();
block = 1;
phase = 'ready';
note = '';
blockEnd = NaN;
slot = 1;
last = double(hdr.nSamples);
lastSeen = last;
initialLabel = hdr.label(:);
initialTypes = types(roi);
initialUnits = units(roi);
lastAnalysis = last;
changedAt = last;
history = zeros(numel(readIdx),0);
clockStart = tic;
freshAt = tic;
stalled = false;
stable = 0;
candidate = 0;
repeats = 0;
demoClosed = false;
trendTime = [];
trendDb = [];
powerDb = NaN;
spectrumMax = min(40,floor((nwin-1)/2)*fs/nwin);
ui = makeDisplay(modeLabel,hdr.label(view),units(view),spectrumMax);
ui.blockCount = numel(plan.labels);
finish = onCleanup(@() closeSession(ui.fig,players)); %#ok<NASGU>
updatePrompt(ui,phase,block,note);
drawnow;

while isgraphics(ui.fig)
    drawnow;
    if ~isgraphics(ui.fig), break; end
    action = getappdata(ui.fig,'action');
    if strcmp(action,'reset')
        stopSpeech(players);
        setappdata(ui.fig,'action','');
        blockScores(:) = NaN;
        model = struct();
        block = 1; phase = 'ready'; note = '';
        stable = 0; candidate = 0; repeats = 0;
        demoClosed = false;
        trendTime = []; trendDb = []; powerDb = NaN;
        set(ui.threshold,'YData',[NaN NaN]);
        set(ui.trend,'XData',NaN,'YData',NaN);
        updatePrompt(ui,phase,block,note);
        action = '';
    end
    if demo
        % Simulate 50 ms acquisition packets on a monotonic clock.
        packet = round(0.05*fs);
        newest = packet*floor(toc(clockStart)*fs/packet);
    else
        live = ft_read_header(source,'cache',true,'retry',false);
        newTypes = headerText(live,'chantype');
        newUnits = headerText(live,'chanunit');
        if live.Fs ~= fs || live.nTrials ~= 1 || ~isequal(live.label(:),initialLabel) || ...
                ~isequal(newTypes(roi),initialTypes) || ~isequal(newUnits(roi),initialUnits)
            error('串流的標頭或通道設定已變更。請重新啟動並校正。');
        end
        newest = double(live.nSamples);
    end
    if newest < lastSeen
        error('樣本編號已重設。請以新一段 acquisition 重新啟動及校正。');
    end
    lastSeen = newest;
    if newest == last
        if toc(freshAt) > 3 && ~stalled
            stopSpeech(players);
            stalled = true;
            history = history(:,[]);
            trendTime = []; trendDb = []; powerDb = NaN;
            stable = 0; candidate = 0; repeats = 0;
            if strcmp(phase,'collect')
                phase = 'ready';
                blockScores(:,block) = NaN;
                note = '串流曾中斷，請重收本段。';
            end
            setappdata(ui.fig,'action','');
            set(ui.button,'Enable','off');
            set(ui.message,'String','等待新資料，語音已暫停。');
            clearLivePlots(ui);
        end
        pause(0.04);
        continue
    end
    freshAt = tic;
    if stalled || newest-last > capacity
        % Realign at the stream head. Never splice across an unseen interval.
        stopSpeech(players);
        history = history(:,[]);
        last = newest;
        lastAnalysis = last;
        changedAt = last;
        trendTime = []; trendDb = []; powerDb = NaN;
        stable = 0; candidate = 0; repeats = 0;
        stalled = false;
        if strcmp(phase,'collect')
            phase = 'ready';
            blockScores(:,block) = NaN;
        end
        note = '已追上最新樣本，等待新的完整分析窗。';
        setappdata(ui.fig,'action','');
        clearLivePlots(ui);
        updatePrompt(ui,phase,block,note);
        continue
    end
    first = last+1;
    if demo
        x = fakeSamples(first:newest,fs,readIdx,demoClosed,strcmp(phase,'feedback'),changedAt,noise);
    else
        x = ft_read_data(source,'header',live,'begsample',first,'endsample',newest, ...
            'chanindx',readIdx,'checkboundary',false);
    end
    if ~isequal(size(x), [numel(readIdx), newest-first+1])
        error('讀取的通道數或樣本數與 header 不符。請確認串流並重新啟動。');
    end
    history = [history, double(x)]; %#ok<AGROW>
    history = history(:,max(1,end-capacity+1):end);
    last = newest;
    firstStored = last-size(history,2)+1;

    % Anchor only on a newly received acquisition packet after the operator clicks.
    if strcmp(action,'go')
        setappdata(ui.fig,'action','');
        if strcmp(phase,'ready')
            phase = 'collect'; slot = 1;
            blockEnd = last+plan.blockSamples;
            demoClosed = mod(block,2)==0;
            note = '';
        elseif strcmp(phase,'passed')
            phase = 'feedback'; changedAt = last;
            stable = 0; candidate = 0; repeats = 0;
        end
        updatePrompt(ui,phase,block,note);
    end

    if strcmp(phase,'collect')
        % Count back from the 30 s endpoint to avoid rounding drift at fractional Fs.
        while slot <= plan.windows
            nextEnd = blockEnd-(plan.windows-slot)*nwin;
            if nextEnd > last, break; end
            startAt = nextEnd-nwin+1;
            if startAt >= firstStored
                cols = (startAt:nextEnd)-firstStored+1;
                blockScores(slot,block) = measure(history(roiRow,cols),winTime,cfg.maxPeakToPeak);
            end
            slot = slot+1;
        end
        if slot > plan.windows
            if nnz(isfinite(blockScores(:,block))) < plan.minValid
                blockScores(:,block) = NaN;
                phase = 'ready'; note = '有效視窗不足，請確認波形後重收本段。';
            elseif block < size(blockScores,2)
                block = block+1;
                phase = 'ready'; note = '';
            else
                model = fitModel(blockScores,plan.minValid);
                if model.pass, phase = 'passed'; else, phase = 'failed'; end
                note = sprintf('訓練中位數 睜 %.1f / 閉 %.1f dB | 門檻 %.1f dB | 驗證 睜 %.0f%% / 閉 %.0f%%', ...
                    model.openMedianDb,model.closedMedianDb,model.thresholdDb, ...
                    100*model.openRecall,100*model.closedRecall);
                fprintf('%s\n',note);
            end
            updatePrompt(ui,phase,block,note);
        else
            left = max(0,(blockEnd-last)/fs);
            set(ui.message,'String',sprintf('第 %d/%d 段，請保持%s，剩餘 %.1f 秒', ...
                block,ui.blockCount,eyeLabel(block),left));
        end
    end

    updateRaw(ui,history(viewRow,:),fs);
    if size(history,2) >= nwin && last-lastAnalysis >= hop
        [powerDb,f,pwr] = measure(history(roiRow,end-nwin+1:end),winTime,cfg.maxPeakToPeak);
        lastAnalysis = last;
        set(ui.spectrum,'XData',f,'YData',pwr);
        t = (last-1)/fs;
        recent = trendTime >= t-30;
        trendTime = [trendTime(recent), t]; %#ok<AGROW>
        trendDb = [trendDb(recent), powerDb]; %#ok<AGROW>
        set(ui.trend,'XData',trendTime-t,'YData',trendDb);
        if isfield(model,'thresholdDb')
            set(ui.threshold,'YData',model.thresholdDb*[1 1]);
        end
        if strcmp(phase,'feedback') && last-changedAt >= nwin
            [stable,candidate,repeats,emit] = decide(powerDb,model.thresholdDb,stable,candidate,repeats);
            if emit, sendFeedback(stable,cfg,players); end
            if ~isfinite(powerDb)
                message = '訊號品質不足，等待有效分析窗。';
            elseif stable == 0
                message = '正在確認眼睛狀態…';
            elseif stable == 1
                message = '推估睜眼';
            else
                message = '推估閉眼';
            end
            set(ui.message,'String',message);
        end
    end
    set(ui.info,'String',sprintf('%s   |   Fs %.3g Hz   |   buffer sample %.0f   |   Alpha %.1f dB', ...
        modeLabel,fs,last,powerDb));
    pause(0.035);
end

result = model;
result.source = source;
result.Fs = fs;
result.channels = hdr.label(roi);
result.epochDb = blockScores;
result.blockLabels = plan.labels;
end

function plan = calibrationPlan(fs)
% Four 30 s blocks. After ~2 s for settling, score 14 disjoint 2 s windows.
plan.labels = {'open1','closed1','open2','closed2'};
plan.blockSamples = round(30*fs);
plan.windowSamples = round(2*fs);
plan.windows = 14;
plan.minValid = ceil(0.75*plan.windows);
end

function idx = matchChannels(requested, available)
assert(~isempty(requested),'請至少指定一個通道。');
normal = @(s) regexprep(upper(string(s(:))),'\s+','');
labels = normal(available);
wanted = normal(requested);
assert(numel(unique(wanted)) == numel(wanted),'所選通道重複。');
idx = zeros(1,numel(wanted));
for k = 1:numel(wanted)
    ix = find(labels==wanted(k));
    if numel(ix) ~= 1
        error('找不到唯一的通道 %s。用 hdr.label 查看實際名稱後，設定 cfg.channels / cfg.displayChannels。',char(wanted(k)));
    end
    idx(k) = ix;
end
end

function values = headerText(hdr, field)
values = repmat({'unknown'},numel(hdr.label),1);
if isfield(hdr,field) && numel(hdr.(field)) == numel(values)
    tmp = cellstr(string(hdr.(field)));
    values = tmp(:);
end
end

function checkSensors(labels,units,types)
% A Neuromag label can identify the coil family even with a sparse buffer header.
for group = {units,types}
    known = lower(string(group{1}(:)));
    known = known(~ismember(known,["","unknown","n/a"]));
    assert(numel(unique(known))<=1,'Alpha 分析通道須為相同感測器類型、相同單位。');
end
labels = regexprep(upper(string(labels(:))),'\s+','');
neuromag = ~cellfun('isempty',regexp(cellstr(labels),'^MEG[0-9]{3}[123]$','once'));
if all(neuromag)
    isMag = endsWith(labels,"1");
    assert(all(isMag) || ~any(isMag),'請分開使用 Neuromag magnetometer 與 planar gradiometer。');
end
end

function [db,f,psdDb] = measure(x,t,cap)
% FieldTrip normalizes the single Hann taper to unit energy and its FFT by
% sqrt(2/N). abs(F).^2 is one-sided power per bin at positive interior bins.
% Average channel POWERS, then sum alpha bins. Opposite sensor signs are fine.
df = (1/mean(diff(t)))/numel(t);
lastBin = min(floor((numel(t)-1)/2),floor(40/df+1e-8));
bins = ceil(1/df-1e-8):lastBin;
f = bins*df;
db = NaN; psdDb = nan(size(f));
if any(~isfinite(x(:))), return; end
span = max(x,[],2)-min(x,[],2);
deviation = abs(bsxfun(@minus,x,median(x,2)));
if any(span==0 | span>cap) || any(max(deviation,[],2)>15*median(deviation,2))
    return
end
[F,~,actualF] = ft_specest_mtmfft(x,t,'taper','hanning','freqoi','all', ...
    'polyorder',0,'verbose',false);
power = abs(reshape(F(1,:,bins+1),size(x,1),[])).^2;
p = mean(power,1);
f = reshape(actualF(bins+1),1,[]);
isAlpha = f>=8-1e-8 & f<=13+1e-8;
alpha = sum(p(isAlpha));
if alpha>0 && isfinite(alpha)
    db = 10*log10(alpha);
    psdDb = 10*log10(max(p/df,realmin));
end
end

function m = fitModel(v,minValid)
% Train only on the first pair. Reserve the entire second pair for validation.
op = v(:,1); cl = v(:,2);
m.openMedianDb = median(op(isfinite(op)));
m.closedMedianDb = median(cl(isfinite(cl)));
m.thresholdDb = (m.openMedianDb+m.closedMedianDb)/2;
op = v(isfinite(v(:,3)),3);
cl = v(isfinite(v(:,4)),4);
m.openRecall = mean(op<m.thresholdDb);
m.closedRecall = mean(cl>=m.thresholdDb);
m.pass = all(sum(isfinite(v),1)>=minValid) && m.closedMedianDb>m.openMedianDb && ...
    m.openRecall>=0.75 && m.closedRecall>=0.75;
end

function [stable,pending,count,emit] = decide(db,threshold,stable,pending,count)
emit = false;
if ~isfinite(db)
    stable = 0; pending = 0; count = 0;
    return
end
proposal = 1 + (db>=threshold);  % 1=open, 2=closed
if proposal==pending
    count = min(count+1,3);
else
    pending = proposal;
    count = 1;
end
if count>=3 && stable~=proposal
    stable = proposal;
    emit = true;
end
end

function players = voicePlayers(cfg)
% State 1 is open, state 2 is closed. Load both clips before acquisition.
if isfield(cfg,'openWav') || isfield(cfg,'closedWav')
    assert(isfield(cfg,'openWav') && isfield(cfg,'closedWav'), ...
        '請同時指定 cfg.openWav（眼睛睜開）和 cfg.closedWav（眼睛閉上）。');
    paths = {cfg.openWav,cfg.closedWav};
else
    paths = {[tempname '.wav'],[tempname '.wav']};
    cleanup = onCleanup(@() removeSpeechFiles(paths)); %#ok<NASGU>
    try
        renderSpeech(paths);
    catch cause
        error('meg_alpha_live:VoiceUnavailable', ...
            ['中文語音準備失敗。請確認 Windows 已安裝 System.Speech 可使用的中文語音，' ...
             '或以 cfg.openWav 和 cfg.closedWav 指定兩個錄音檔。\n%s'],cause.message);
    end
end
players = cell(1,2);
for k = 1:2
    [wave,rate] = audioread(paths{k});
    assert(~isempty(wave) && size(wave,2)<=2 && all(isfinite(wave(:))) && any(wave(:)~=0), ...
        '請確認語音檔為有聲的單聲道或雙聲道錄音。');
    players{k} = audioplayer(wave,rate);
end
end

function renderSpeech(paths)
assert(ispc,'此模式使用 Windows 語音合成。其他平台請指定 WAV 錄音。');
NET.addAssembly('System.Speech');
synth = System.Speech.Synthesis.SpeechSynthesizer();
release = onCleanup(@() synth.Dispose()); %#ok<NASGU>
voices = synth.GetInstalledVoices();
voiceName = '';
for k = 0:double(voices.Count)-1
    voice = voices.Item(int32(k));
    if ~voice.Enabled, continue; end
    locale = char(voice.VoiceInfo.Culture.Name);
    if strcmpi(locale,'zh-TW')
        voiceName = char(voice.VoiceInfo.Name);
        break
    elseif isempty(voiceName) && any(strcmpi(locale,{'zh-CN','zh-SG'}))
        voiceName = char(voice.VoiceInfo.Name);
    end
end
assert(~isempty(voiceName),'找不到已啟用的華語語音。');
synth.SelectVoice(voiceName);
fprintf('中文語音 | %s\n',voiceName);
phrases = {'眼睛睜開','眼睛閉上'};
if ~strcmpi(char(synth.Voice.Culture.Name),'zh-TW')
    phrases = {'眼睛睁开','眼睛闭上'};
end
for k = 1:2
    synth.SetOutputToWaveFile(paths{k});
    synth.Speak(phrases{k});
    synth.SetOutputToNull();
end
end

function removeSpeechFiles(paths)
for k = 1:numel(paths)
    if isfile(paths{k}), delete(paths{k}); end
end
end

function sendFeedback(state,cfg,players)
% Replace the built-in output with cfg.feedbackFcn = @(state) ... .
states = {'open','closed'};
if ~isempty(cfg.feedbackFcn)
    cfg.feedbackFcn(states{state});
elseif ~isempty(players)
    stopSpeech(players);    % Cancel an outdated phrase on rapid switches.
    play(players{state});   % Continue acquiring MEG while speech plays.
end
end

function x = fakeSamples(samples,fs,channelIndex,closed,freeRun,origin,noise)
t = (samples-1)/fs;
if freeRun
    closed = mod(floor((samples-origin-1)/(7*fs)),2)==1;
end
amp = 16+64*closed;
phase = (channelIndex(:)-1)*1.7;
x = bsxfun(@times,amp,sin(bsxfun(@plus,2*pi*10*t,phase))) ...
    + 12*sin(bsxfun(@plus,2*pi*19*t,phase/2)) ...
    + 8*randn(noise,numel(channelIndex),numel(t));
end

function ui = makeDisplay(name,labels,units,spectrumMax)
ui.fig = figure('Name',[name ' | Alpha 回饋'],'NumberTitle','off','Color','w', ...
    'Units','normalized','Position',[.06 .10 .88 .78],'MenuBar','none','ToolBar','none');
setappdata(ui.fig,'action','');
ui.info = uicontrol(ui.fig,'Style','text','Units','normalized','Position',[.03 .93 .94 .05], ...
    'BackgroundColor','w','HorizontalAlignment','left','FontSize',12,'String',name);
n = numel(labels);
ui.raw = gobjects(n,1);
ui.gain = ones(n,1);
for k = 1:n
    ax = axes('Parent',ui.fig,'Position',[.095 .24+(n-k)*.63/n .43 .60/n]);
    ui.raw(k) = plot(ax,NaN,NaN,'Color',[.09 .33 .56]);
    unit = char(units{k});
    if strcmp(unit,'T')
        ui.gain(k) = 1e15; unit = 'fT';
    elseif strcmp(unit,'T/m')
        ui.gain(k) = 1e13; unit = 'fT/cm';
    elseif isempty(unit) || strcmpi(unit,'unknown')
        unit = 'stream unit';
    end
    ylabel(ax,{labels{k},unit},'Interpreter','none','Rotation',0,'HorizontalAlignment','right');
    xlim(ax,[-6 0]); grid(ax,'on');
    if k==1, title(ax,'原始 MEG 波形'); end
    if k==n, xlabel(ax,'相對最新樣本的時間 (s)'); else, set(ax,'XTickLabel',[]); end
end
a = axes('Parent',ui.fig,'Position',[.62 .62 .34 .25]);
ui.spectrum = plot(a,NaN,NaN,'Color',[.06 .42 .42],'LineWidth',1.3);
xlim(a,[1 spectrumMax]); grid(a,'on'); xlabel(a,'頻率 (Hz)'); ylabel(a,'PSD (dB re 1 unit²/Hz)');
title(a,'後頭部平均功率譜');
hold(a,'on'); xline(a,8,':','8'); xline(a,13,':','13');
a = axes('Parent',ui.fig,'Position',[.62 .24 .34 .25]);
ui.trend = plot(a,NaN,NaN,'Color',[.42 .22 .58],'LineWidth',1.4);
hold(a,'on');
ui.threshold = plot(a,[-30 0],[NaN NaN],'--','Color',[.75 .30 .09],'LineWidth',1.2);
xlim(a,[-30 0]); grid(a,'on'); xlabel(a,'相對最新分析窗的時間 (s)'); ylabel(a,'Alpha (dB re 1 unit²)');
title(a,'8–13 Hz 功率與個人門檻');
ui.message = uicontrol(ui.fig,'Style','text','Units','normalized','Position',[.03 .08 .94 .07], ...
    'BackgroundColor','w','HorizontalAlignment','left','FontSize',13);
ui.button = uicontrol(ui.fig,'Style','pushbutton','Units','normalized','Position',[.03 .015 .52 .065], ...
    'FontSize',12,'Callback',@(s,~) setappdata(ancestor(s,'figure'),'action','go'));
uicontrol(ui.fig,'Style','pushbutton','Units','normalized','Position',[.58 .015 .18 .065], ...
    'FontSize',11,'String','重新校正','Callback',@(s,~) setappdata(ancestor(s,'figure'),'action','reset'));
uicontrol(ui.fig,'Style','pushbutton','Units','normalized','Position',[.79 .015 .18 .065], ...
    'FontSize',11,'String','結束','Callback',@(s,~) delete(ancestor(s,'figure')));
end

function updateRaw(ui,x,fs)
t = ((1:size(x,2))-size(x,2))/fs;
for k = 1:size(x,1)
    set(ui.raw(k),'XData',t,'YData',x(k,:)*ui.gain(k));
end
end

function clearLivePlots(ui)
set([ui.raw(:);ui.spectrum;ui.trend],'XData',NaN,'YData',NaN);
set(ui.info,'String','等待新資料');
end

function s = eyeLabel(block)
if mod(block,2), s = '睜眼'; else, s = '閉眼'; end
end

function updatePrompt(ui,phase,block,note)
enabled = 'off';
switch phase
    case 'ready'
        eye = eyeLabel(block);
        msg = sprintf('第 %d/%d 段（30 秒），請口頭提示受試者%s。確認動作後按下方按鈕。', ...
            block,ui.blockCount,eye);
        button = [eye '已就緒，開始記錄'];
        enabled = 'on';
    case 'collect'
        msg = ['請保持' eyeLabel(block)]; button = '記錄中';
    case 'passed'
        msg = '校正通過。'; button = '開始自由睜閉眼回饋'; enabled = 'on';
    case 'failed'
        msg = '校正未通過，請檢查通道與動作，再按「重新校正」。'; button = '等待重新校正';
    case 'feedback'
        msg = '等待完整分析窗與連續三次判定。'; button = '自由睜閉眼回饋進行中';
end
if ~isempty(note), msg = [msg '  ' note]; end
set(ui.message,'String',msg);
set(ui.button,'String',button,'Enable',enabled);
end

function stopSpeech(players)
for k = 1:numel(players)
    if isplaying(players{k}), stop(players{k}); end
end
end

function closeSession(fig,players)
stopSpeech(players);
if isgraphics(fig), delete(fig); end
end

function ok = selfTest()
% Verify the installed FieldTrip scaling, integration, calibration split and
% feedback transitions with known signals. No buffer, figure or audio device.
fs = 1000; t = (0:2*fs-1)/fs;
x = 4*sin(2*pi*10*t); y = 4*sin(2*pi*20*t);
[p,f,spec] = measure([x;-x],t,Inf);
[~,peak] = max(spec);
assert(abs(f(peak)-10)<1e-6 && abs(p-10*log10(4^2/2))<.05);
assert(abs(measure([2*x;-2*x],t,Inf)-p-10*log10(4))<.01);
assert(measure(y,t,Inf)<p-40);
assert(isnan(measure(zeros(size(x)),t,Inf)));
assert(isnan(measure(x,t,1)));
spike = x; spike(37) = 500; assert(isnan(measure(spike,t,Inf)));
x(10) = NaN; assert(isnan(measure(x,t,Inf)));
plan = calibrationPlan(fs);
assert(isequal(plan.labels,{'open1','closed1','open2','closed2'}));
assert(plan.blockSamples == 30*fs && plan.blockSamples-plan.windows*plan.windowSamples == 2*fs);
v = repmat([2 10 3 12],plan.windows,1);
m = fitModel(v,plan.minValid); assert(m.pass && m.thresholdDb==6);
v(1:3,4) = 1;
m = fitModel(v,plan.minValid); assert(m.pass && m.closedRecall==11/14);
v(4,4) = 1;
m = fitModel(v,plan.minValid); assert(~m.pass && m.thresholdDb==6);
v(:,4) = 12; v(1:4,1) = NaN;
m = fitModel(v,plan.minValid); assert(~m.pass);
stable = 0; pending = 0; count = 0; emissions = [];
for db = [2 2 2 2 8 2 8 8 8 8 NaN]
    [stable,pending,count,emit] = decide(db,6,stable,pending,count);
    if emit, emissions(end+1) = stable; end %#ok<AGROW>
end
assert(isequal(emissions,[1 2]) && stable==0);
ok = true;
fprintf('PASS: spectrum, alpha power, held-out calibration, signal rejection and state-change feedback.\n');
end
