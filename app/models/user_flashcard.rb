class UserFlashcard < ApplicationRecord
  belongs_to :user
  belongs_to :flashcard

  validates :status, presence: true
  validates :user_id, uniqueness: { scope: :flashcard_id }

  PREVIEW_QUALITIES = [ 1, 3, 4, 5 ].freeze

  # Cards never reviewed have next_review = NULL; treat them as due now.
  scope :due, -> { where("next_review IS NULL OR next_review <= ?", Time.current) }

  # Simple SM-2 Algorithm adaptation
  def review(quality, now: Time.current)
    # quality: 0-5
    # 0: total blackout, 1: incorrect, but remembered, 2: incorrect, but easy to recall
    # 3: correct, but difficult, 4: correct, after hesitation, 5: perfect response
    schedule = compute_schedule(quality, now: now)

    self.repetitions = schedule[:repetitions]
    self.interval = schedule[:interval]
    self.status = schedule[:status]
    self.ease_factor = schedule[:ease_factor]
    self.next_review = schedule[:next_review]
    save!
  end

  def preview_intervals(now: Time.current)
    PREVIEW_QUALITIES.each_with_object({}) do |quality, previews|
      schedule = compute_schedule(quality, now: now)
      days = schedule[:interval]
      previews[quality] = {
        days: days,
        label: self.class.format_interval_label(days)
      }
    end
  end

  def self.format_interval_label(days)
    return "En esta sesión" if days.to_i <= 0
    return "1 día" if days.to_i == 1

    "#{days.to_i} días"
  end

  private

  def compute_schedule(quality, now: Time.current)
    q = quality.to_i
    current_reps = repetitions.to_i
    current_interval = interval.to_i
    current_ef = (ease_factor || 2.5).to_f

    if q >= 3
      next_interval = next_interval_for_pass(q, current_reps, current_interval, current_ef)
      next_repetitions = current_reps + 1
      next_status = "reviewing"
      next_review_at = now + next_interval.days
    else
      next_repetitions = 0
      next_interval = 0
      next_status = "learning"
      next_review_at = now
    end

    next_ef = current_ef + (0.1 - (5 - q) * (0.08 + (5 - q) * 0.02))
    next_ef = 1.3 if next_ef < 1.3

    {
      repetitions: next_repetitions,
      interval: next_interval,
      status: next_status,
      ease_factor: next_ef,
      next_review: next_review_at
    }
  end

  def next_interval_for_pass(quality, current_reps, current_interval, current_ef)
    if current_reps == 0
      return case quality
      when 3 then 1
      when 4 then 3
      else 6
      end
    end

    base = [ current_interval, 1 ].max
    good_interval = if current_reps == 1
      [ (base * 2).round, 6 ].max
    else
      [ (base * current_ef).round, base + 1 ].max
    end

    case quality
    when 3
      hard = current_reps == 1 ? [ (good_interval * 0.6).round, base + 1 ].max : [ (base * 1.2).round, base + 1 ].max
      [ hard, good_interval - 1 ].min.clamp(1, good_interval)
    when 4
      good_interval
    else
      [ (good_interval * 1.3).round, good_interval + 1 ].max
    end
  end
end
