%% rt_t2_framework.m  --  outline for measuring t2 (computation time)
% t2 = from "MATLAB sees the new data" to "the output command is issued".
% It depends entirely on WHAT you compute, so this is a frame: put your
% own processing into the three placeholder functions at the bottom and
% keep the timing code as it is.
%
% Run it on the simulated source first (see rt_minimal_loop.m), but with
% the real channel count and sampling rate, because cost scales with both.
% Then repeat at the scanner: the acquisition load can change the result.

BUF   = 'buffer://localhost:1972';
WIN_S = 0.5;  N = 500;                  % window length, number of iterations
STAGES = {'read', 'preprocess', 'feature', 'decide', 'output'};

ft_defaults;
hdr  = ft_read_header(BUF, 'cache', true);
win  = round(WIN_S * hdr.Fs);
chan = 1:hdr.nChans;                    % <- your channel selection
state = my_init(hdr);                   % filters, weights, thresholds, ...
T = nan(N, numel(STAGES));              % ms per stage
last = hdr.nSamples;

for i = 1:N
  ft_read_data(BUF, 'header', hdr, 'begsample', last+1, 'endsample', last+1, ...
               'chanindx', 1, 'blocking', true, 'timeout', 5);
  t = tic;                                                          % detection
  hdr = ft_read_header(BUF, 'cache', true);  e = hdr.nSamples;
  dat = ft_read_data(BUF, 'header', hdr, 'begsample', e-win+1, 'endsample', e, 'chanindx', chan);
  T(i,1) = 1000*toc(t);
  [dat, state] = my_preprocess(dat, state);       T(i,2) = 1000*toc(t);
  [feat, state] = my_feature(dat, state);         T(i,3) = 1000*toc(t);
  go = my_decide(feat, state);                    T(i,4) = 1000*toc(t);
  if go
    % rt_send_trigger(...);                       % the same call as in your experiment
  end
  T(i,5) = 1000*toc(t);
  last = e;
end

%% Report: cumulative times -> per-stage times
dS = diff([zeros(N,1) T], 1, 2);
for k = 1:numel(STAGES)
  s = sort(dS(:,k));
  fprintf('%-11s median %6.2f ms   95th %6.2f   99th %6.2f   max %6.2f\n', STAGES{k}, ...
          median(s), s(ceil(.95*N)), s(ceil(.99*N)), s(end));
end
s = sort(T(:,end));
fprintf('%-11s median %6.2f ms   95th %6.2f   99th %6.2f   max %6.2f\n', 't2 total', ...
        median(s), s(ceil(.95*N)), s(ceil(.99*N)), s(end));
% Rule: the 99th percentile of t2 must stay well below one chunk interval,
% otherwise the loop falls behind and t1 grows too.

%% ---- placeholders: replace with the MEG measure you decide on ---------
function state = my_init(hdr)
state = struct('fs', hdr.Fs);           % e.g. design filters, load a spatial filter
end
function [dat, state] = my_preprocess(dat, state)
dat = dat - mean(dat, 2);               % e.g. detrend, spatial filter (w' * dat), band-pass
end
function [feat, state] = my_feature(dat, state)
feat = mean(dat(:).^2);                 % e.g. alpha power, peak frequency, predicted phase
end
function go = my_decide(feat, state)
go = false;                             % e.g. feat > threshold, or phase within tolerance
end
