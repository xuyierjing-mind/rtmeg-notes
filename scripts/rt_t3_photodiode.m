%% rt_t3_photodiode.m  --  measure t3 (output command -> light on screen)
% Part A runs on the STIMULUS computer (Psychtoolbox). Each trial it sends a
% "command" trigger into STI101 and then asks for a flip that shows a white
% patch under a photodiode. The photodiode is wired to a MEG MISC channel,
% so both events are on the MEG clock:  t3 = photodiode onset - command trigger.
% Part B is the offline analysis of the recorded FIF.
% Run the two parts separately (Ctrl+Enter runs one %% section).

%% ===== Part A: stimulus side (Psychtoolbox) ==============================
CMD_VAL = 32;  N = 200;  OUTPUT = 'print';
PsychDefaultSetup(2);
scr = max(Screen('Screens'));
[win, rect] = PsychImaging('OpenWindow', scr, 0);
ifi = Screen('GetFlipInterval', win);
Priority(MaxPriority(win));
pd  = [rect(3)-80 rect(4)-80 rect(3) rect(4)];   % photodiode patch, bottom-right
tFlip = nan(N, 2);
for i = 1:N
  WaitSecs(0.4 + 0.3*rand);             % random gaps, so commands fall anywhere in a frame
  Screen('FillRect', win, 1, pd);
  rt_set_line(CMD_VAL, OUTPUT);         % "MATLAB issues the output command"
  tCmd = GetSecs;
  vbl  = Screen('Flip', win);           % next possible refresh
  rt_set_line(0, OUTPUT);               % reset AFTER the flip, so no pulse wait sits inside t3
  tFlip(i,:) = [tCmd, vbl];
  Screen('Flip', win, vbl + 3*ifi);     % patch off after ~3 frames
end
Priority(0); sca;
save('rt_t3_ptb.mat', 'tFlip', 'ifi');  % vbl - tCmd = PTB's own view of the wait

%% ===== Part B: offline analysis ===========================================
DATASET = 't3_test_raw.fif';  PD_CHAN = 'MISC001';  CMD_VAL = 32;
cfg = []; cfg.dataset = DATASET; cfg.channel = {'STI101', PD_CHAN};
data = ft_preprocessing(cfg);  fs = data.fsample;
sti = round(data.trial{1}(strcmp(data.label, 'STI101'), :));
pdv = data.trial{1}(strcmp(data.label, PD_CHAN), :);

cmd = find(diff([0 sti]) > 0 & bitand(sti, CMD_VAL) > 0);
thr = (min(pdv) + max(pdv)) / 2;                    % half-way threshold
pon = find(diff([pdv(1) pdv] > thr) == 1);          % photodiode rising edges

t3 = nan(size(cmd));
for i = 1:numel(cmd)
  j = find(pon > cmd(i) & pon <= cmd(i) + 0.2*fs, 1);
  if ~isempty(j), t3(i) = (pon(j) - cmd(i)) / fs * 1000; end
end
t3 = t3(~isnan(t3));  s = sort(t3);
fprintf('t3: n=%d  mean %.1f  SD %.1f  median %.1f  95th %.1f  range %.1f-%.1f ms\n', ...
        numel(s), mean(s), std(s), median(s), s(ceil(.95*end)), s(1), s(end));
figure; histogram(t3, 40); xlabel('t3 (ms)'); ylabel('count');
% Expect a spread of about one refresh interval (16.7 ms at 60 Hz) on top
% of a fixed display lag. If the photodiode polarity is inverted, use -pdv.

function rt_set_line(value, mode)
% Sets the trigger lines and returns at once (no pulse wait).
persistent io addr
switch mode
  case 'print', if value, fprintf('cmd %d\n', value); end
  case 'lpt'                            % Windows + io64; replace with your method
    if isempty(io), io = io64; io64(io); addr = hex2dec('378'); end
    io64(io, addr, value);
end
end
