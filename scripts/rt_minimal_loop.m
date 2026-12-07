%% rt_minimal_loop.m
% A complete, minimal real-time loop:
%   connect -> wait for new data -> read newest window -> compute -> decide
%   -> close the loop (trigger + on-screen feedback) -> log -> clean up
%
% Test it first with a simulated source (no scanner needed). In a SECOND
% MATLAB session run:
%   cfg = []; cfg.channel = {'O1','Oz','O2','P3','Pz','P4'};
%   cfg.fsample = 1000; cfg.blocksize = 0.03;
%   cfg.target.dataset = 'buffer://localhost:1972';
%   ft_realtime_signalproxy(cfg)
% At the scanner, set BUF to the acquisition computer, e.g.
% 'buffer://<acquisition-host>:1972', after neuromag2ft is running.
%
% Needs: FieldTrip on the path. No other toolbox.

%% 1. Settings (the only part you normally edit)
BUF      = 'buffer://localhost:1972';
CHANS    = 'MEGGRAD';     % channel group; later use a list of occipital channels
WIN_S    = 0.5;           % analysis window (s)
STEP_S   = 0.1;           % update interval (s); keep >= one chunk
BAND     = [8 12];        % band of interest (Hz)
REF      = [1 40];        % reference band for relative power (Hz)
CALIB_S  = 10;            % first seconds used to set the threshold
RUN_S    = 60;            % total run time (s)
TRIG_VAL = 8;             % trigger value sent when the condition is met
OUTPUT   = 'print';       % 'print' (testing) or 'lpt' (parallel port, see rt_send_trigger)

%% 2. Connect and read the header once
ft_defaults;
hdr  = ft_read_header(BUF, 'cache', true);
fs   = hdr.Fs;
win  = round(WIN_S  * fs);
step = round(STEP_S * fs);
chan = match_str(hdr.label, ft_channelselection(CHANS, hdr.label));
if isempty(chan)                        % e.g. the simulated source has no MEG labels
  warning('No "%s" channels found; using all channels.', CHANS);
  chan = 1:hdr.nChans;
end
fprintf('Connected: %d channels at %g Hz; using %d channels.\n', hdr.nChans, fs, numel(chan));

% things that do not change inside the loop are computed once
taper = 0.5 - 0.5*cos(2*pi*(0:win-1)/(win-1));   % Hann window
freq  = (0:win-1) * fs / win;
inB   = freq >= BAND(1) & freq <= BAND(2);
inR   = freq >= REF(1)  & freq <= REF(2);

%% 3. Prepare the output side of the loop
fig = figure('Name', 'Feedback', 'NumberTitle', 'off');
hb  = bar(0); ylim([0 1]); ylabel('relative alpha power');
hl  = yline(0, 'r--', 'threshold', 'Visible', 'off');
maxN = ceil(RUN_S / STEP_S) + 10;
logT = nan(maxN, 6);    % [toc, newest sample, value, fired, t2 (ms), samples behind]
cleanup = onCleanup(@() save('rt_minimal_log.mat', 'logT', 'fs'));   % runs even after Ctrl-C

%% 4. Main loop
thr  = NaN;
last = max(hdr.nSamples, win);          % newest sample already handled
n    = 0;
t0   = tic;
while toc(t0) < RUN_S && ishandle(fig)
  % 4a. WAIT until at least one new chunk exists (blocking, no busy polling)
  try
    ft_read_data(BUF, 'header', hdr, 'begsample', last+step, 'endsample', last+step, ...
                 'chanindx', 1, 'blocking', true, 'timeout', 2);
  catch
    warning('No new data for 2 s. Is neuromag2ft running and acquisition on Go?');
    break
  end
  tDetect = tic;                        % t2 starts here

  % 4b. READ the newest window (always the most recent samples)
  hdr = ft_read_header(BUF, 'cache', true);
  e   = hdr.nSamples;
  dat = ft_read_data(BUF, 'header', hdr, 'begsample', e-win+1, 'endsample', e, 'chanindx', chan);

  % 4c. COMPUTE relative band power, averaged over channels
  dat   = dat - mean(dat, 2);
  P     = abs(fft(dat .* taper, [], 2)).^2;
  value = sum(mean(P(:, inB), 1)) / sum(mean(P(:, inR), 1));

  % 4d. DECIDE (calibrate the threshold during the first CALIB_S seconds)
  n = n + 1;
  if toc(t0) < CALIB_S
    fired = false;
  else
    if isnan(thr)
      thr = median(logT(1:n-1, 3), 'omitnan');
      hl.Value = thr;  hl.Visible = 'on';
      fprintf('Threshold set to %.3f\n', thr);
    end
    fired = value > thr;
  end

  % 4e. ACT: close the loop
  if fired
    rt_send_trigger(TRIG_VAL, OUTPUT);
  end
  hb.YData = value;                     % visual feedback (neurofeedback-style)
  drawnow limitrate

  % 4f. LOG
  logT(n, :) = [toc(t0), e, value, fired, 1000*toc(tDetect), hdr.nSamples - e];
  last = e;
end

%% 5. Clean up
logT = logT(1:n, :);
fprintf('Done: %d updates. t2 median %.1f ms, 95th pct %.1f ms.\n', n, ...
        median(logT(:,5)), pct(logT(:,5), 95));
clear cleanup                            % saves rt_minimal_log.mat

%% ------------------------------------------------------------------------
function rt_send_trigger(value, mode)
% Replace the 'lpt' branch with your lab's trigger method (parallel port,
% DIO card, USB trigger box, VPixx...). Measure its latency once (see 04).
persistent io addr
switch mode
  case 'print'
    fprintf('trigger %d at %s\n', value, datestr(now, 'HH:MM:SS.FFF'));
  case 'lpt'                            % Windows + io64 (third-party MEX)
    if isempty(io), io = io64; io64(io); addr = hex2dec('378'); end
    io64(io, addr, value); pause(0.005); io64(io, addr, 0);   % 5 ms pulse
end
end

function y = pct(x, p)
% percentile without the Statistics Toolbox
x = sort(x(~isnan(x)));  y = x(max(1, ceil(p/100*numel(x))));
end
