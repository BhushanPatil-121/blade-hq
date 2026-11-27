-- BladeHQ database schema (complete, final version). Safe to run repeatedly.
-- The resource runs this automatically on start; you normally never run it by hand.
-- Run it manually only if your database user is not allowed to CREATE/ALTER tables.
-- Statements are separated by semicolons; do not put semicolons inside strings.

CREATE TABLE IF NOT EXISTS `adminpanel_staff` (
  `id` INT UNSIGNED NOT NULL AUTO_INCREMENT,
  `username` VARCHAR(32) NOT NULL,
  `password_hash` VARCHAR(255) NOT NULL,
  `role` VARCHAR(32) NOT NULL DEFAULT 'support',
  `totp_secret` VARCHAR(64) DEFAULT NULL,
  `linked_license` VARCHAR(80) DEFAULT NULL,
  `must_change_password` TINYINT(1) NOT NULL DEFAULT 0,
  `totp_enabled` TINYINT(1) NOT NULL DEFAULT 0,
  `created_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `last_login` TIMESTAMP NULL DEFAULT NULL,
  `disabled` TINYINT(1) NOT NULL DEFAULT 0,
  PRIMARY KEY (`id`),
  UNIQUE KEY `uq_username` (`username`),
  KEY `idx_license` (`linked_license`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS `adminpanel_sessions` (
  `id` INT UNSIGNED NOT NULL AUTO_INCREMENT,
  `token_hash` CHAR(64) NOT NULL,
  `csrf_token` VARCHAR(64) NOT NULL,
  `staff_id` INT UNSIGNED NOT NULL,
  `ip` VARCHAR(64) NOT NULL,
  `user_agent` VARCHAR(255) DEFAULT NULL,
  `created_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `expires_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  UNIQUE KEY `uq_token` (`token_hash`),
  KEY `idx_staff` (`staff_id`),
  KEY `idx_expires` (`expires_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS `adminpanel_login_attempts` (
  `id` INT UNSIGNED NOT NULL AUTO_INCREMENT,
  `ip` VARCHAR(64) NOT NULL,
  `username` VARCHAR(64) NOT NULL,
  `success` TINYINT(1) NOT NULL DEFAULT 0,
  `created_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  KEY `idx_ip` (`ip`, `created_at`),
  KEY `idx_user` (`username`, `created_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS `adminpanel_sessions_play` (
  `id` INT UNSIGNED NOT NULL AUTO_INCREMENT,
  `license` VARCHAR(80) NOT NULL,
  `citizenid` VARCHAR(50) DEFAULT NULL,
  `joined_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `left_at` TIMESTAMP NULL DEFAULT NULL,
  `source_name` VARCHAR(100) DEFAULT NULL,
  `ip_hash` VARCHAR(64) DEFAULT NULL,
  `last_heartbeat` TIMESTAMP NULL DEFAULT NULL,
  PRIMARY KEY (`id`),
  KEY `idx_citizenid` (`citizenid`),
  KEY `idx_license` (`license`),
  KEY `idx_left` (`left_at`),
  KEY `idx_joined` (`joined_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS `adminpanel_playtime` (
  `citizenid` VARCHAR(50) NOT NULL,
  `license` VARCHAR(80) NOT NULL,
  `total_seconds` BIGINT UNSIGNED NOT NULL DEFAULT 0,
  `first_seen` TIMESTAMP NULL DEFAULT NULL,
  `last_seen` TIMESTAMP NULL DEFAULT NULL,
  `sessions_count` INT UNSIGNED NOT NULL DEFAULT 0,
  PRIMARY KEY (`citizenid`),
  KEY `idx_license` (`license`),
  KEY `idx_total` (`total_seconds`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS `adminpanel_money_logs` (
  `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  `citizenid` VARCHAR(50) NOT NULL,
  `account` VARCHAR(32) NOT NULL,
  `action` VARCHAR(16) NOT NULL,
  `amount` BIGINT NOT NULL,
  `balance_after` BIGINT DEFAULT NULL,
  `reason` VARCHAR(255) DEFAULT NULL,
  `related_cid` VARCHAR(50) DEFAULT NULL,
  `created_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  KEY `idx_citizenid` (`citizenid`, `created_at`),
  KEY `idx_created` (`created_at`),
  KEY `idx_amount` (`amount`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS `adminpanel_combat_logs` (
  `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  `event_type` VARCHAR(16) NOT NULL,
  `killer_cid` VARCHAR(50) DEFAULT NULL,
  `killer_license` VARCHAR(80) DEFAULT NULL,
  `victim_cid` VARCHAR(50) DEFAULT NULL,
  `victim_license` VARCHAR(80) DEFAULT NULL,
  `weapon` VARCHAR(64) DEFAULT NULL,
  `distance` FLOAT DEFAULT NULL,
  `headshot` TINYINT(1) NOT NULL DEFAULT 0,
  `killer_coords` VARCHAR(80) DEFAULT NULL,
  `victim_coords` VARCHAR(80) DEFAULT NULL,
  `created_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  KEY `idx_killer` (`killer_cid`, `created_at`),
  KEY `idx_victim` (`victim_cid`, `created_at`),
  KEY `idx_killer_license` (`killer_license`),
  KEY `idx_victim_license` (`victim_license`),
  KEY `idx_created` (`created_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS `adminpanel_activity_logs` (
  `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  `citizenid` VARCHAR(50) DEFAULT NULL,
  `license` VARCHAR(80) DEFAULT NULL,
  `category` VARCHAR(32) NOT NULL,
  `details` LONGTEXT DEFAULT NULL,
  `created_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  KEY `idx_citizenid` (`citizenid`, `created_at`),
  KEY `idx_license` (`license`),
  KEY `idx_category` (`category`, `created_at`),
  KEY `idx_created` (`created_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS `adminpanel_admin_logs` (
  `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  `staff_id` INT UNSIGNED DEFAULT NULL,
  `staff_name` VARCHAR(64) DEFAULT NULL,
  `action` VARCHAR(64) NOT NULL,
  `target_cid` VARCHAR(50) DEFAULT NULL,
  `target_license` VARCHAR(80) DEFAULT NULL,
  `details` LONGTEXT DEFAULT NULL,
  `ip` VARCHAR(64) DEFAULT NULL,
  `created_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  KEY `idx_staff` (`staff_id`, `created_at`),
  KEY `idx_target_cid` (`target_cid`),
  KEY `idx_target_license` (`target_license`),
  KEY `idx_created` (`created_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS `adminpanel_notes` (
  `id` INT UNSIGNED NOT NULL AUTO_INCREMENT,
  `license` VARCHAR(80) DEFAULT NULL,
  `citizenid` VARCHAR(50) DEFAULT NULL,
  `staff_id` INT UNSIGNED DEFAULT NULL,
  `note` TEXT NOT NULL,
  `created_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  KEY `idx_license` (`license`),
  KEY `idx_citizenid` (`citizenid`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS `adminpanel_flags` (
  `id` INT UNSIGNED NOT NULL AUTO_INCREMENT,
  `citizenid` VARCHAR(50) DEFAULT NULL,
  `type` VARCHAR(48) NOT NULL,
  `severity` TINYINT NOT NULL DEFAULT 1,
  `details` LONGTEXT DEFAULT NULL,
  `created_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `resolved` TINYINT(1) NOT NULL DEFAULT 0,
  `assigned_staff` INT UNSIGNED NULL DEFAULT NULL,
  PRIMARY KEY (`id`),
  KEY `idx_citizenid` (`citizenid`),
  KEY `idx_resolved` (`resolved`, `created_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS `adminpanel_stats_history` (
  `id` INT UNSIGNED NOT NULL AUTO_INCREMENT,
  `players_online` INT NOT NULL DEFAULT 0,
  `peak` INT NOT NULL DEFAULT 0,
  `created_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  KEY `idx_created` (`created_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS `adminpanel_economy_snapshots` (
  `id` INT UNSIGNED NOT NULL AUTO_INCREMENT,
  `total_cash` BIGINT NOT NULL DEFAULT 0,
  `total_bank` BIGINT NOT NULL DEFAULT 0,
  `created_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  KEY `idx_created` (`created_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS `adminpanel_reports` (
  `id` INT UNSIGNED NOT NULL AUTO_INCREMENT,
  `reporter_cid` VARCHAR(50) DEFAULT NULL,
  `message` TEXT NOT NULL,
  `status` VARCHAR(16) NOT NULL DEFAULT 'open',
  `assigned_staff` INT UNSIGNED DEFAULT NULL,
  `created_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  KEY `idx_status` (`status`, `created_at`),
  KEY `idx_reporter` (`reporter_cid`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS `adminpanel_identifiers` (
  `license` VARCHAR(80) NOT NULL,
  `kind` VARCHAR(16) NOT NULL,
  `value` VARCHAR(80) NOT NULL,
  `last_seen` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (`license`, `kind`, `value`),
  KEY `idx_value` (`kind`, `value`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Shield (detections, settings, heatmap)
CREATE TABLE IF NOT EXISTS `adminpanel_shield_events` (
  `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  `citizenid` VARCHAR(50) NULL,
  `license` VARCHAR(80) NULL,
  `name` VARCHAR(80) NULL,
  `type` VARCHAR(40) NOT NULL,
  `severity` TINYINT UNSIGNED NOT NULL DEFAULT 1,
  `action` VARCHAR(12) NOT NULL DEFAULT 'log',
  `details` TEXT NULL,
  `created_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  KEY `idx_type` (`type`, `created_at`),
  KEY `idx_license` (`license`),
  KEY `idx_created` (`created_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS `adminpanel_shield_settings` (
  `skey` VARCHAR(64) NOT NULL,
  `svalue` MEDIUMTEXT NOT NULL,
  `updated_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (`skey`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS `adminpanel_heatmap` (
  `cell_x` INT NOT NULL,
  `cell_y` INT NOT NULL,
  `bucket` INT UNSIGNED NOT NULL,
  `n` INT UNSIGNED NOT NULL DEFAULT 0,
  PRIMARY KEY (`cell_x`, `cell_y`, `bucket`),
  KEY `idx_bucket` (`bucket`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
