package models

// Recognition task status
const (
	RECOGNITION_TASK_STATUS_PENDING    uint8 = 0
	RECOGNITION_TASK_STATUS_PROCESSING uint8 = 1
	RECOGNITION_TASK_STATUS_COMPLETED  uint8 = 2
	RECOGNITION_TASK_STATUS_FAILED     uint8 = 3
)

// RecognitionTask represents an async AI receipt image recognition task stored in database
type RecognitionTask struct {
	TaskId         int64  `xorm:"PK"`
	Uid            int64  `xorm:"INDEX(IDX_recognition_task_uid_deleted_created) NOT NULL"`
	Deleted        bool   `xorm:"INDEX(IDX_recognition_task_uid_deleted_created) NOT NULL"`
	Status         uint8  `xorm:"NOT NULL"`
	Progress       uint8  `xorm:"NOT NULL"`
	ProgressText   string `xorm:"VARCHAR(64)"`
	Source         string `xorm:"VARCHAR(20)"`
	ImageExtension string `xorm:"VARCHAR(10) NOT NULL"`
	TimezoneOffset int16
	TimezoneName   string `xorm:"VARCHAR(64)"`
	ResultCount    int32
	ResultJson     string `xorm:"TEXT"`
	// 人工确认入账后的最终结果与实际创建的交易 ID（训练标签用）
	Imported         bool   `xorm:"NOT NULL DEFAULT 0"`
	ImportedCount    int32  `xorm:"NOT NULL DEFAULT 0"`
	FinalResultJson  string `xorm:"TEXT"`
	TransactionIds   string `xorm:"TEXT"`
	ImportedUnixTime int64  `xorm:"NOT NULL DEFAULT 0"`
	// 人工审阅批注（识别结果有问题时记录的具体说明，用作训练素材与后续规则整理）
	ReviewNote string `xorm:"TEXT"`
	// 用户手动撤销过本次自动入账（阻止客户端自动再次入账，需用户手动确认入账）
	ImportUndone      bool   `xorm:"NOT NULL DEFAULT 0"`
	Reviewed          bool   `xorm:"NOT NULL DEFAULT 0"`
	ReviewedUnixTime  int64  `xorm:"NOT NULL DEFAULT 0"`
	ErrorMessage      string `xorm:"VARCHAR(255)"`
	ClientIp          string `xorm:"VARCHAR(39)"`
	CreatedUnixTime   int64  `xorm:"INDEX(IDX_recognition_task_uid_deleted_created)"`
	UpdatedUnixTime   int64
	StartedUnixTime   int64
	CompletedUnixTime int64
	DeletedUnixTime   int64
}

// RecognitionTaskResponse represents a view-object of an async recognition task
type RecognitionTaskResponse struct {
	TaskId           int64                             `json:"taskId,string"`
	Status           uint8                             `json:"status"`
	Progress         uint8                             `json:"progress"`
	ProgressText     string                            `json:"progressText,omitempty"`
	Source           string                            `json:"source,omitempty"`
	CreatedAt        int64                             `json:"createdAt"`
	StartedAt        int64                             `json:"startedAt,omitempty"`
	CompletedAt      int64                             `json:"completedAt,omitempty"`
	TransactionCount int32                             `json:"transactionCount,omitempty"`
	Transactions     []*RecognizedReceiptImageResponse `json:"transactions,omitempty"`
	Imported         bool                              `json:"imported,omitempty"`
	ImportedCount    int32                             `json:"importedCount,omitempty"`
	ReviewNote       string                            `json:"reviewNote,omitempty"`
	Reviewed         bool                              `json:"reviewed,omitempty"`
	ImportUndone     bool                              `json:"importUndone,omitempty"`
	ErrorMessage     string                            `json:"errorMessage,omitempty"`
}

// ToRecognitionTaskResponse converts database model to view-object
func (t *RecognitionTask) ToRecognitionTaskResponse(transactions []*RecognizedReceiptImageResponse) *RecognitionTaskResponse {
	resp := &RecognitionTaskResponse{
		TaskId:           t.TaskId,
		Status:           t.Status,
		Progress:         t.Progress,
		ProgressText:     t.ProgressText,
		Source:           t.Source,
		CreatedAt:        t.CreatedUnixTime,
		StartedAt:        t.StartedUnixTime,
		CompletedAt:      t.CompletedUnixTime,
		TransactionCount: t.ResultCount,
		Imported:         t.Imported,
		ImportedCount:    t.ImportedCount,
		ReviewNote:       t.ReviewNote,
		Reviewed:         t.Reviewed,
		ImportUndone:     t.ImportUndone,
		ErrorMessage:     t.ErrorMessage,
	}

	if len(transactions) > 0 {
		resp.Transactions = transactions
	}

	return resp
}
