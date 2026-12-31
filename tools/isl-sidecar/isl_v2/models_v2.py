"""PyTorch sequence models for SignTalk v2 (135-feature 32-frame landmark pipeline)."""
from __future__ import annotations

import torch
from torch import nn


class BiLSTMAttentionV2(nn.Module):
    """4-layer BiLSTM + dot-product attention baseline adapted to v2 135-dim features."""

    def __init__(
        self,
        num_classes: int,
        input_size: int = 135,
        hidden_size: int = 128,
        num_layers: int = 4,
        dropout: float = 0.25,
    ) -> None:
        super().__init__()
        self.input_size = input_size
        self.hidden_size = hidden_size
        self.num_layers = num_layers
        self.num_classes = num_classes

        self.rnn = nn.LSTM(
            input_size=input_size,
            hidden_size=hidden_size,
            num_layers=num_layers,
            batch_first=True,
            bidirectional=True,
            dropout=dropout if num_layers > 1 else 0.0,
        )
        width = hidden_size * 2
        self.attn_fc1 = nn.Linear(width, width, bias=False)
        self.attn_fc2 = nn.Linear(width * 2, width, bias=False)
        self.head_drop = nn.Dropout(dropout)
        self.fc = nn.Linear(width, num_classes)

    def forward(self, frames: torch.Tensor, lengths: torch.Tensor | None = None) -> torch.Tensor:
        if lengths is None:
            sequence, _ = self.rnn(frames)
            batch, time, _ = sequence.shape
            hidden = sequence[:, -1, :]
            projected = self.attn_fc1(sequence)
            scores = torch.einsum("bth,bh->bt", projected, hidden)
        else:
            packed = nn.utils.rnn.pack_padded_sequence(
                frames, lengths.cpu(), batch_first=True, enforce_sorted=False
            )
            packed_out, _ = self.rnn(packed)
            sequence, _ = nn.utils.rnn.pad_packed_sequence(packed_out, batch_first=True)
            batch, time, _ = sequence.shape
            last = (lengths - 1).clamp(min=0)
            hidden = sequence[torch.arange(batch, device=sequence.device), last]
            projected = self.attn_fc1(sequence)
            scores = torch.einsum("bth,bh->bt", projected, hidden)
            mask = torch.arange(time, device=sequence.device)[None, :] >= lengths.to(sequence.device)[:, None]
            scores = scores.masked_fill(mask, -1e9)

        weights = torch.softmax(scores, dim=1)
        context = torch.einsum("bt,bth->bh", weights, sequence)
        joined = torch.cat([context, hidden], dim=1)
        attended = torch.tanh(self.attn_fc2(joined))
        return self.fc(self.head_drop(attended))


class TemporalCNNV2(nn.Module):
    """Lightweight dilated 1D Temporal CNN comparison model on (B, 32, 135) sequences."""

    def __init__(
        self,
        num_classes: int,
        input_size: int = 135,
        channels: int = 96,
        dropout: float = 0.30,
    ) -> None:
        super().__init__()
        self.input_size = input_size
        self.channels = channels
        self.num_classes = num_classes

        self.net = nn.Sequential(
            nn.Conv1d(input_size, channels, kernel_size=3, padding=1),
            nn.BatchNorm1d(channels),
            nn.GELU(),
            nn.Dropout(dropout),
            nn.Conv1d(channels, channels, kernel_size=3, dilation=2, padding=2),
            nn.BatchNorm1d(channels),
            nn.GELU(),
            nn.Dropout(dropout),
            nn.Conv1d(channels, channels, kernel_size=3, dilation=4, padding=4),
            nn.BatchNorm1d(channels),
            nn.GELU(),
        )
        self.head_drop = nn.Dropout(dropout)
        self.fc = nn.Linear(channels * 2, num_classes)

    def forward(self, frames: torch.Tensor, lengths: torch.Tensor | None = None) -> torch.Tensor:
        # frames: (B, T, C) -> Conv1d expects (B, C, T)
        x = frames.transpose(1, 2)
        h = self.net(x)
        if lengths is not None:
            t_len = h.shape[2]
            mask = (torch.arange(t_len, device=h.device)[None, :] < lengths.to(h.device)[:, None]).unsqueeze(1)
            denom = lengths.to(h.device, dtype=h.dtype).clamp(min=1.0).unsqueeze(1)
            mean_pool = (h * mask).sum(dim=2) / denom
            max_pool = h.masked_fill(~mask, -1e9).max(dim=2).values
        else:
            mean_pool = h.mean(dim=2)
            max_pool = h.max(dim=2).values
        pooled = torch.cat([mean_pool, max_pool], dim=1)
        return self.fc(self.head_drop(pooled))


def build_model(model_type: str, num_classes: int, config: dict | None = None) -> nn.Module:
    """Instantiate a v2 sequence classifier from type & config dict."""
    cfg = config or {}
    if model_type == "bilstm":
        return BiLSTMAttentionV2(
            num_classes=num_classes,
            input_size=int(cfg.get("input_size", 135)),
            hidden_size=int(cfg.get("hidden_size", 128)),
            num_layers=int(cfg.get("num_layers", 4)),
            dropout=float(cfg.get("dropout", 0.25)),
        )
    if model_type == "tcnn":
        return TemporalCNNV2(
            num_classes=num_classes,
            input_size=int(cfg.get("input_size", 135)),
            channels=int(cfg.get("channels", 96)),
            dropout=float(cfg.get("dropout", 0.30)),
        )
    raise ValueError(f"Unknown model_type: {model_type!r}")

