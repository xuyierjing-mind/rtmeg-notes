%% rt_t1_echo.m  --  measure t1 (+ output latency) with a trigger echo
% Idea: a trigger appears in STI101 -> it travels through neuromag2ft and the
% buffer -> MATLAB detects it -> MATLAB immediately sends an ECHO trigger
% back into STI101. Offline, (echo sample - trigger sample)/Fs is measured
% on the MEG clock only, so no clock synchronisation is needed:
%       R = t1 + t2 + t_out      ->      t1 = R - t2 - t_out
% t2 is logged here (tiny, because nothing is computed); t_out is the
% trigger hardware latency (measure once with an oscilloscope, or assume
% ~0 for a parallel port / DIO card).
%
% Important for MEGIN: neuromag2ft streams samples, not buffer events, so we
% look for rising edges in the STI101 samples ourselves (ft_read_event on the
% buffer will not see them).
%
% Before running: start neuromag2ft, press Go, start Record raw, then run
% this script, then start the trigger source (see "Internal trigger
% generator" on this page). Analyse the saved FIF with rt_t1_analysis.m.

%% Settings
BUF      = 'buffer://localhost:1972';   % at the scanner: 'buffer://<acquisition-host>:1972'
STI      = 'STI101';                    % combined trigger channel
TRIG_IN  = 1;      % value of the incoming test trigger (check on your system)
TRIG_OUT = 16;     % echo value; must be a line that is free and recorded
N_TRIALS = 300;    % stop after this many detected triggers
OUTPUT   = 'print';% 'print' while testing, 'lpt' at the scanner

%% Connect
ft_defaults;
hdr = ft_read_header(BUF, 'cache', true);
sti = find(strcmp(hdr.label, STI));
assert(~isempty(sti), 'Channel %s not found in the buffer header.', STI);
fs   = hdr.Fs;
last = hdr.nSamples;                    % newest sample already handled
prev = 0;                               % last STI value seen (for edge detection)

% log of every chunk arrival (free jitter information) and every echo
chunkLog = nan(1e5, 2);                 % [MATLAB time (s), nSamples]
echoLog  = nan(N_TRIALS, 5);            % [trig sample, newest sample, t2 (ms), toc, samples after trig]
nc = 0; ne = 0; t0 = tic;

%% Loop: wait for each new chunk, scan it for a rising edge
while ne < N_TRIALS
  try   % blocks until sample last+1 exists, i.e. until the next chunk arrives
    ft_read_data(BUF, 'header', hdr, 'begsample', last+1, 'endsample', last+1, ...
                 'chanindx', sti, 'blocking', true, 'timeout', 5);
  catch
    warning('No new data for 5 s; stopping.'); break
  end
  tArr = toc(t0);
  hdr  = ft_read_header(BUF, 'cache', true);
  e    = hdr.nSamples;
  nc   = nc + 1;  chunkLog(nc, :) = [tArr, e];

  x    = round(ft_read_data(BUF, 'header', hdr, 'begsample', last+1, 'endsample', e, 'chanindx', sti));
  up   = find(diff([prev x]) > 0);      % rising edges, including at the chunk border
  prev = x(end);
  for k = up
    if x(k) == TRIG_IN                  % use bitand(x(k),TRIG_IN) if lines can overlap
      tDet = tic;
      rt_send_trigger(TRIG_OUT, OUTPUT);
      ne = ne + 1;
      echoLog(ne, :) = [last+k, e, 1000*toc(tDet), toc(t0), e-(last+k)];
    end
  end
  last = e;
end

%% Save and quick look
chunkLog = chunkLog(1:nc, :);  echoLog = echoLog(1:ne, :);
save('rt_t1_log.mat', 'chunkLog', 'echoLog', 'fs');
d = diff(chunkLog(:,2));  dt = 1000*diff(chunkLog(:,1));
fprintf('%d chunks: size median %d samples; arrival interval median %.1f ms, SD %.1f ms\n', ...
        nc, median(d), median(dt), std(dt));
fprintf('%d echoes sent; t2 median %.2f ms\n', ne, median(echoLog(:,3)));
% Column 5 tells you where the trigger fell inside its chunk. Age of the
% NEWEST sample = age of trigger sample - column5/fs. If column 5 only takes
% a few values, your trigger timing is locked to the chunks (see tip above).

function rt_send_trigger(value, mode)
persistent io addr
switch mode
  case 'print'
    fprintf('echo %d\n', value);
  case 'lpt'                            % Windows + io64; replace with your method
    if isempty(io), io = io64; io64(io); addr = hex2dec('378'); end
    io64(io, addr, value); pause(0.005); io64(io, addr, 0);
end
end
