%% rt_t1_analysis.m  --  offline: trigger-to-echo delay on the MEG clock
% Reads the raw FIF recorded during rt_t1_echo.m.
DATASET  = 'echo_test_raw.fif';
TRIG_IN  = 1;  TRIG_OUT = 16;
MAX_LAG  = 0.3;                          % s; an echo later than this counts as missing
T2_MS    = 0.1;                          % median t2 from rt_t1_log.mat
TOUT_MS  = 0;                            % trigger hardware latency, if measured

cfg = [];  cfg.dataset = DATASET;  cfg.channel = 'STI101';
data = ft_preprocessing(cfg);
fs   = data.fsample;
x    = round(data.trial{1});
on   = find(diff([0 x]) > 0);           % rising edges
val  = x(on);
tIn  = on(val == TRIG_IN);
tOut = on(bitand(val, TRIG_OUT) > 0);    % echo may add on top of a held line

R = nan(size(tIn));
for i = 1:numel(tIn)
  j = find(tOut > tIn(i) & tOut <= tIn(i) + MAX_LAG*fs, 1);
  if ~isempty(j), R(i) = (tOut(j) - tIn(i)) / fs * 1000; end
end
fprintf('%d triggers, %d echoes found, %d missing\n', numel(tIn), sum(~isnan(R)), sum(isnan(R)));
ok = ~isnan(R);  tOk = tIn(ok);  R = R(ok);
t1 = R - T2_MS - TOUT_MS;
s  = sort(t1);  p = @(q) s(max(1, ceil(q/100*numel(s))));
fprintf('t1: mean %.1f  SD %.1f  median %.1f  95th %.1f  99th %.1f  range %.1f-%.1f ms\n', ...
        mean(t1), std(t1), median(t1), p(95), p(99), s(1), s(end));

figure;
subplot(1,2,1); histogram(t1, 30); xlabel('t1 (ms)'); ylabel('count'); title('Distribution');
subplot(1,2,2); plot(tOk/fs, t1, '.'); xlabel('time in run (s)'); ylabel('t1 (ms)');
title('Drift check: should be flat');
