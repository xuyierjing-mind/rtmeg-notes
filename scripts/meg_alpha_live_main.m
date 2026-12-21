addpath('D:\fieldtrip-20240731\');   % 改成你們的 FieldTrip 主目錄
ft_defaults

meg_alpha_live('selftest')       % 通過時會印出 PASS
meg_alpha_live('demo')           % 模擬排練，按「結束」離開




source = 'buffer://localhost:1972';

hdr = ft_read_header(source);
disp(hdr.Fs)
disp(hdr.label)

cfg = struct();
cfg.channels = {'MEG2041','MEG2111','MEG2031','MEG2121'};
cfg.displayChannels = cfg.channels;
result = meg_alpha_live(source, cfg);